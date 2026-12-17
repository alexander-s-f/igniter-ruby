# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module BookingTypes
  class USZip < Igniter::Scalar
    base String
    purpose "Identify a five-digit US postal code."
    must(:five_digits) { |zip| zip.match?(/\A[0-9]{5}\z/) }
  end

  class UsdCents < Igniter::Scalar
    base Integer
    must(:nonnegative) { |amount| amount >= 0 }
  end

  class Instant < Igniter::Scalar
    base Time
    must(:utc, &:utc?)
  end

  class SearchCriteria < Igniter::Record
    field :zip, USZip
    field :services, Igniter::List[Symbol]
    field :at, Instant
  end

  class Offer < Igniter::Record
    field :technician, String
    field :start_at, Instant
    field :end_at, Instant
    field :price_cents, Igniter::Option[UsdCents]
    must(:positive_window) { |start_at:, end_at:| end_at > start_at }
  end

  class CoverageResult < Igniter::Variant
    case_of :outside_service_area, "No active company serves this ZIP."
    case_of :select_services, "Choose a service."
    case_of :no_common_provider, "No company covers all services."
    case_of :covered, "Available providers.", providers: Igniter::NonEmptyList[String]
  end

  class SearchResult < Igniter::Variant
    cases_from CoverageResult, only: %i[outside_service_area select_services no_common_provider]
    case_of :no_availability, "No suitable visit window."
    case_of :offers_ready, "Visits available.", offers: Igniter::NonEmptyList[Offer]
  end

  RSpec.describe Igniter::Type do
    let(:now) { Time.utc(2026, 12, 17) }
    let(:offer) { { technician: "Ada", start_at: now, end_at: now + 60, price_cents: 0 } }

    it "checks the representation before the predicate without coercion" do
      expect(USZip.check("01234").value!).to eq("01234")
      expect(USZip.check(1234).violation.code).to eq(:wrong_type)
      expect(USZip.check("1234").violation.rule).to eq(:five_digits)
      expect(USZip.describe).to include(base: "String", rules: [:five_digits], purpose: /postal/)
    end

    it "snapshots nested values without freezing, deduplicating or parsing the originals" do
      zip = +"01234"
      services = %i[washer washer]
      criteria = SearchCriteria.build!(zip: zip, services: services, at: now)
      zip.clear
      services.clear
      now.localtime("+02:00")
      expect(criteria.zip).to eq("01234")
      expect(criteria.services).to eq(%i[washer washer])
      expect(criteria.at).to be_utc
      expect([criteria, criteria.zip, criteria.services, criteria.at, criteria.to_h]).to all(be_frozen)
      expect(SearchCriteria.build(zip: "01234", services: [], at: "2026-12-17").violation.path).to eq([:at])
    end

    it "requires exact symbol keys; nil, zero and missing are different" do
      expect(Offer.build!(**offer, price_cents: nil).price_cents).to be_nil
      expect(Offer.build!(**offer).price_cents).to eq(0)
      expect(Offer.build(**offer.except(:price_cents)).violation.code).to eq(:missing_field)
      expect(Offer.check(offer.transform_keys(&:to_s))).to be_failure
      expect(Offer.build(**offer, private_input: "secret").violation.code).to eq(:unexpected_field)
      expect(Offer.build(**offer, price_cents: -1).violation.rule).to eq(:nonnegative)
      expect(Igniter::Option[FalseClass].check(false).value!).to be(false)
    end

    it "reports the first broken nested path and no raw data" do
      result = SearchResult.build(tag: :offers_ready, offers: [offer, offer.merge(end_at: now)])
      expect(result).to be_failure
      expect(result.violation.path).to eq([:offers_ready, :offers, 1])
      expect(result.explain.fetch(:violation)).to include(type: Offer.name, rule: :positive_window)
      expect(JSON.generate(result.explain)).not_to include("Ada")
      expect { result.value! }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation).to equal(result.violation)
      end
    end

    it "describes ordered cases, imports and payload types without materializing a result" do
      expect(SearchResult.variants.keys).to eq(%i[outside_service_area select_services no_common_provider no_availability offers_ready])
      expect(SearchResult.variants).to be_frozen
      expect(SearchResult.variants.fetch(:outside_service_area).origin).to be(CoverageResult)
      ready = SearchResult.variants.fetch(:offers_ready)
      expect([ready, ready.fields, ready.description]).to all(be_frozen)
      expect(ready.fields).to eq(offers: Igniter::NonEmptyList[Offer])
      expect(SearchResult.offers_ready).to eq(:offers_ready)
      expect(JSON.generate(SearchResult.describe)).to include("BookingTypes::Offer", "Visits available.")
    end

    it "exposes only active fields and supports Ruby patterns" do
      SearchResult.variants.each_key do |tag|
        next if tag == :offers_ready

        result = SearchResult.build!(tag: tag)
        expect(result).not_to respond_to(:offers)
        expect(result.deconstruct_keys(nil)).to eq(tag: tag)
      end
      ready = SearchResult.build!(tag: SearchResult.offers_ready, offers: [offer])
      ready => SearchResult[tag: :offers_ready, offers: [Offer[technician:, price_cents:]]]
      expect([technician, price_cents]).to eq(["Ada", 0])
      expect(ready.offers).to be_frozen
    end

    it "rejects illegal cases, incomplete payloads and nominal substitutions" do
      expect(SearchResult.build(tag: :covered)).to be_failure
      expect(SearchResult.build(tag: "no_availability")).to be_failure
      expect(SearchResult.build(tag: :no_availability, offers: [])).to be_failure
      expect(SearchResult.build(tag: :offers_ready)).to be_failure
      expect(SearchResult.build(tag: :offers_ready, offers: []).violation.code).to eq(:empty_list)
      expect(SearchResult.check(CoverageResult.build!(tag: :select_services))).to be_failure
    end

    it "admits raw children once, reuses admitted records and does not replay checks for explanation" do
      calls = 0
      child = Class.new(Igniter::Record) do
        field :price, Integer
        must(:nonnegative) do |price:|
          calls += 1
          price >= 0
        end
      end
      child.describe
      expect(child.build(price: "0")).to be_failure
      expect(calls).to eq(0)
      item = child.build!(price: 0)
      result = Igniter::List[child].check([item, { price: 1 }])
      expect(result.value!.first).to equal(item)
      2.times { result.explain }
      expect(calls).to eq(2)
    end

    it "does not disguise a broken rule as a rejection" do
      broken = Class.new(Igniter::Scalar) do
        base String
        must(:broken) { |key| {}.fetch(key) }
      end
      expect { broken.check("missing") }.to raise_error(KeyError)
    end
  end
end
