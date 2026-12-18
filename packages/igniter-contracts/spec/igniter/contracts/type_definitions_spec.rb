# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe "Igniter type definitions" do
  let(:error) { Igniter::Types::DefinitionError }

  it "rejects missing and unsupported shapes" do
    [Igniter::Scalar, Igniter::Record, Igniter::Variant].each do |kind|
      expect { Class.new(kind).describe }.to raise_error(error)
    end
    expect { Class.new(Igniter::Scalar) { base Hash } }.to raise_error(error)
    expect { Class.new(Igniter::Record) { field :item, Object } }.to raise_error(error)
    expect { Igniter::Option[nil] }.to raise_error(error)
    expect { Igniter::Option[NilClass] }.to raise_error(error)
    expect { Igniter::Option[Igniter::Option[String]] }.to raise_error(error)
    expect { Igniter::List[String, Integer] }.to raise_error(ArgumentError)
  end

  it "checks field collisions and rule dependencies at declaration" do
    record = Class.new(Igniter::Record) { field :price, Integer }
    expect { record.field(:price, Integer) }.to raise_error(error)
    expect { record.field(:class, Symbol) }.to raise_error(error)
    expect { record.field(:itself_again, record) }.to raise_error(error)
    expect { record.must(:bad) { |amount:| amount.positive? } }.to raise_error(error)
    record.must(:positive) { |price:| price.positive? }
    expect { record.must(:positive) { |price:| price >= 0 } }.to raise_error(error)
  end

  it "exposes sealed fields without allowing edits or implicit structural subtyping" do
    left = Class.new(Igniter::Record) { field :label, String }
    right = Class.new(Igniter::Record) { field :label, String }
    expect(left.fields).to be_frozen
    expect { left.field(:code, Symbol) }.to raise_error(error)
    expect { Class.new(left) }.to raise_error(error)
    expect(Igniter::List[left]).not_to eq(Igniter::List[right])
    expect(right.check(left.build!(label: "test"))).to be_failure
  end

  it "rejects edits to a nested schema after it has been referenced" do
    child = Class.new(Igniter::Scalar) { base String }
    list = Igniter::List[child]
    expect { child.must(:present) { |value| !value.empty? } }.to raise_error(error)
    expect { list.dup.element = Integer }.to raise_error(FrozenError)
  end

  it "prevents unchecked construction and mutable copies" do
    type = Class.new(Igniter::Record) { field :count, Integer }
    expect { type.new(count: "abc") }.to raise_error(NoMethodError)
    expect { type.allocate }.to raise_error(NoMethodError)
    value = type.build!(count: 0)
    expect { value.dup }.to raise_error(TypeError)
    expect { value.clone(freeze: false) }.to raise_error(TypeError)
  end

  it "does not override a method to expose a tag" do
    type = Class.new(Igniter::Variant) do
      case_of :build, "Build."
      case_of :name, "Name."
    end
    expect(type.build(tag: :build)).to be_success
    expect(type.name).to be_nil
    expect(type.variants.fetch(:name).tag).to eq(:name)
    expect { type.case_of(:late, "Late.") }.to raise_error(error)
  end

  it "names a frozen set of cases without adding a tag or losing the source of imports" do
    tags = %i[outside busy]
    source = Class.new(Igniter::Variant) do
      case_of :outside, "Outside."
      case_of :busy, "Busy."
      case_of :ready, "Ready.", count: Integer
      group :unavailable, tags
    end
    tags.clear
    expect(source.groups).to eq(unavailable: %i[outside busy])
    expect(source.describe[:groups]).to eq(source.groups)
    expect(source.groups).to be_frozen
    expect(source.groups[:unavailable]).to be_frozen
    expect(source.build(tag: :unavailable).violation.code).to eq(:unknown_tag)
    expect { source.group(:late, [:outside]) }.to raise_error(error, /sealed/)

    target = Class.new(Igniter::Variant) { cases_from source, only: :unavailable }
    expect(target.variants.keys).to eq(%i[outside busy])
    expect(target.groups).to be_empty
    expect(target.imports?(source, :busy)).to be(true)
    expect(target.variants[:busy]).to equal(source.variants[:busy])
  end

  it "rejects ambiguous groups and invalid members without partially importing anything" do
    type = Class.new(Igniter::Variant) do
      case_of :empty, "Empty."
      case_of :ready, "Ready.", count: Integer
      group :all, %i[empty ready]
    end
    [[:all, [:empty]], [:ready, [:empty]], ["other", [:empty]], [:bad, []], %i[bad empty],
     [:bad, [:missing]], [:bad, [:all]], [:bad, %i[empty empty]]].each do |name, tags|
      expect { type.group(name, tags) }.to raise_error(error)
    end
    expect { type.case_of(:all, "Not a tag.") }.to raise_error(error)
    target = Class.new(Igniter::Variant)
    expect { target.cases_from(type, only: :all) }.to raise_error(error, /fields/)
    expect { target.cases_from(type, only: :absent) }.to raise_error(error, /absent/)
    target.cases_from(type, only: :empty)
    target.group(:collides, [:empty])
    more = Class.new(Igniter::Variant) do
      case_of :first, "First."
      case_of :collides, "Second."
    end
    expect { target.cases_from(more, only: %i[first collides]) }.to raise_error(error)
    expect(target.variants.keys).to eq([:empty])
  end

  it "imports only explicitly selected cases without payload or partial writes" do
    source = Class.new(Igniter::Variant) do
      case_of :empty, "Empty."
      case_of :ready, "Ready.", count: Integer
    end
    target = Class.new(Igniter::Variant)
    expect { target.cases_from(target, only: [:empty]) }.to raise_error(error)
    expect { target.cases_from(source, only: %i[empty missing]) }.to raise_error(error)
    expect { target.cases_from(source, only: %i[empty ready]) }.to raise_error(error)
    expect { target.cases_from(source, only: %i[empty empty]) }.to raise_error(error)
    target.cases_from(source, only: [:empty])
    expect { target.case_of(:empty, "Override.") }.to raise_error(error)
    expect(target.variants.fetch(:empty)).to equal(source.variants.fetch(:empty))
  end
end
