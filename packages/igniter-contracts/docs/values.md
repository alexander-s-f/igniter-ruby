# Value contracts

Use a scalar to constrain a native value, a [collection](#collection-refinements)
for a list with its own rules, a [map](#typed-maps-and-dictionaries) for a
keyed lookup, a record for related fields, and a variant for alternatives.
Admit a value directly or at a [typed port](ports.md).

```ruby
require "igniter-contracts"

class UsdCents < Igniter::Scalar
  base Integer
  must(:nonnegative) { |amount| amount >= 0 }
end

class Offer < Igniter::Record
  field :start_at, Time
  field :end_at, Time
  field :price_cents, Igniter::Option[UsdCents]
  must(:positive_window) { |start_at:, end_at:| end_at > start_at }
end

class SearchResult < Igniter::Variant
  case_of :no_availability, "No suitable visit window."
  case_of :offers_ready, "Available visits.", offers: Igniter::NonEmptyList[Offer]
end

start = Time.utc(2026, 12, 17, 12)
visit = { start_at: start, end_at: start + 3600, price_cents: 0 }
result = SearchResult.build(tag: SearchResult.offers_ready, offers: [visit])
result.value!.offers.first.price_cents # => 0

invalid = SearchResult.build(tag: :offers_ready, offers: [visit.merge(end_at: start)])
invalid.violation.path # => [:offers_ready, :offers, 0]
invalid.violation.rule # => :positive_window
```

- `.check(candidate)` returns an admission with `success?`, `value` or
  `violation`. Records and variants also accept keyword fields via `.build`.
  `.build!` and `value!` raise `Igniter::Types::AdmissionError` on rejection.
  A valid `no_availability` is a success. Exceptions in predicates propagate.
- Native fields and scalar bases support String, Symbol, Integer, Float, Time,
  TrueClass and FalseClass. No parsing, coercion or defaults. Use
  `Igniter::List[T]` for ordered arrays, `Igniter::NonEmptyList[T]` to require
  an item, and `Igniter::Option[T]` to allow nil on a **required** key.
  Nested options are rejected.
- Exact symbol-keyed hashes become immutable instances with named readers and
  Ruby pattern matching. The same admitted record or variant can be reused
  without replaying predicates. Detached scalars, arrays and maps are checked again.
- `.variants` lists case descriptors. `.groups` maps group names to frozen lists
  of declared tags. A group is not a new tag. Import payload-free cases with
  `cases_from CoverageResult, only: :not_covered` (a group), a single tag or an
  explicit tag list. Imports retain their descriptors, not the source's groups.
  Tag readers are shortcuts for symbols, never constructors.
- A type is sealed on first use, including nesting and `.describe`. Use
  `.describe` for the schema and `admission.explain` for the recorded decision;
  neither runs predicates or includes candidate data. Keep `must` blocks pure:
  Ruby does not sandbox them.

## Collection refinements

Declare a subclass of `Igniter::Collection` with a single `base` of
`Igniter::List[T]` or `Igniter::NonEmptyList[T]`. The base checks the
container and elements before each `must` predicate sees the same frozen
Ruby array. An invalid element keeps its index; a failed collection rule
points at the list itself. Rules test an invariant, never sort, deduplicate
or otherwise repair a candidate.

The type name is a promise on a graph edge. Only that exact declaration
can satisfy a named collection input. A consumer of its declared base can
also use the checked list, but not vice versa. Matching predicates do not
make two named collections interchangeable. There is no implicit conversion
inside a nested list or option. See the [pricing example](ports.md#typed-references-and-projections).

## Typed maps and dictionaries

`Igniter::Map[K, V]` admits an ordinary Ruby Hash and returns a fresh frozen
Hash. `Igniter::Dictionary` adds a name and rules over the whole checked map.

```ruby
require "igniter-contracts"

class Company < Igniter::Record
  field :name, String
end

class UsdCents < Igniter::Scalar
  base Integer
  must(:nonnegative) { |amount| amount >= 0 }
end

Prices = Igniter::Map[Company, Igniter::Option[UsdCents]]

class PublishedPrices < Igniter::Dictionary
  base Prices
  must(:known_prices) { |prices| prices.values.none?(&:nil?) }
end

north = Company.build!(name: "North")
west = Company.build!(name: "West")
prices = Prices.check({ north => 0, west => nil }).value!
prices.fetch(north) # => 0 (free)
prices.fetch(west)  # => nil (unknown)
prices.key?(Company.build!(name: "North")) # => false (a different record)
PublishedPrices.check(prices).violation.rule # => :known_prices
```

- Native and scalar keys use Ruby Hash value semantics. Record keys must
  already be admitted and use **object identity** within the run. Pass the
  same instance to a lookup, not a reconstructed record or display name.
  Use stable scalar IDs instead when crossing a process boundary.
- Neither optional nor container keys are supported. Values may be any
  declared type. An optional value does not make a missing key present:
  use `fetch` to catch missing entries. Default values and procs are not copied.
- Key and value violations use zero-based entry positions, e.g.
  `[:prices, 1, :value]`, never the key itself. Two distinct input entries
  that collide on admission fail with `:duplicate_key`. A Hash cannot
  recover duplicates already overwritten by its producer.
- Map bindings require **both** arguments to match exactly. A dictionary
  may feed its declared base, not vice versa. Project a field containing
  a map as a whole; lookup by key belongs in a named computation.
