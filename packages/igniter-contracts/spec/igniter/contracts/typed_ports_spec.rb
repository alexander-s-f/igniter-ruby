# frozen_string_literal: true

require_relative "../../spec_helper"

module BookingPorts
  class Zip < Igniter::Scalar
    base String
    must(:digits) { |value| value.match?(/\A[0-9]{5}\z/) }
  end

  class Criteria < Igniter::Record
    field :zip, Zip
  end

  class Result < Igniter::Variant
    case_of :empty, "No visits."
    case_of :ready, "Available visits.", visits: Igniter::NonEmptyList[Criteria]
  end

  RSpec.describe "Typed contract ports" do
    let(:contracts) { Igniter::Contracts }

    it "infers required block dependencies and admits nested raw returns before use" do
      graph = contracts.compile do
        input :zip, Zip
        compute(:criteria, returns: Criteria) { |zip:| { zip: zip } }
        compute(:result, returns: Result) { |criteria:| { tag: :ready, visits: [criteria] } }
        output :result, Result
      end

      expect(graph.describe[:ports]).to include(inputs: { zip: Zip.name }, outputs: { result: Result.name })
      result = contracts.execute(graph, inputs: { zip: "01234" })
      visit = result.output(:result).visits.first
      expect(visit).to be_a(Criteria)
      expect(visit).to equal(result.state.fetch(:criteria))
      expect(visit.zip).to eq("01234")
      expect(result.explain.to_s).not_to include("01234")
    end

    it "rejects a nominal output mismatch before running rules or nodes" do
      calls = []
      other = Class.new(Igniter::Scalar) do
        base String
        must(:valid) { |zip| calls << zip }
      end
      report = contracts.compilation_report do
        input :zip, other
        compute(:copy, returns: other) { |zip:| calls << zip }
        output :copy, Zip
      end

      expect(report.compiled_graph).to be_nil
      expect(report.validation_report.findings.map(&:code)).to include(:port_type_mismatch)
      expect(calls).to be_empty
    end

    it "rejects a forward dependency and an invalid or missing type in a typed graph" do
      report = contracts.validation_report do
        compute(:copy, returns: String) { |zip:| zip }
        input :zip, Hash
        output :copy
      end
      expect(report.findings.map(&:code)).to include(:forward_reference, :invalid_port_type, :missing_port_type)
    end

    it "rejects mismatched explicit block dependencies" do
      expect do
        contracts.compile do
          input :zip, Zip
          compute(:copy, returns: Zip, depends_on: :zip) { |other:| other }
          output :copy, Zip
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /copy/)
    end

    it "checks a service signature and admits the ordinary hash returned by call:" do
      service = Class.new do
        def self.call(zip:)
          { zip: zip }
        end
      end
      graph = contracts.compile do
        input :zip, Zip
        compute :criteria, returns: Criteria, depends_on: :zip, call: service
        output :criteria, Criteria
      end
      expect(contracts.execute(graph, inputs: { zip: "01234" }).output(:criteria).zip).to eq("01234")
      expect do
        contracts.compile do
          input :code, Zip
          compute :criteria, returns: Criteria, depends_on: :code, call: service
          output :criteria, Criteria
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /criteria/)
    end

    it "keeps the previous inputs and result together on a rejected update" do
      search = Class.new(Igniter::Contract) do
        define do
          input :zip, Zip
          output :zip, Zip
        end
      end
      run = search.call(zip: "01234")
      expect { run.update_inputs(zip: "bad") }.to raise_error(Igniter::Types::AdmissionError)
      expect(run.inputs).to eq(zip: "01234")
      expect(run.result.zip).to eq("01234")
      expect(run.update_inputs(zip: "10001").result.zip).to eq("10001")
    end

    it "rejects unexpected inputs without including raw names or values in the error" do
      graph = contracts.compile do
        input :zip, Zip
        output :zip, Zip
      end
      expect { contracts.execute(graph, inputs: { zip: "10001", private_key: "secret" }) }
        .to raise_error(Igniter::Types::AdmissionError) do |error|
          expect(error.violation.code).to eq(:unexpected_input)
          expect(error.message).not_to match(/private_key|secret/)
        end
    end

    it "preflights all typed inputs before running any producer" do
      called = false
      graph = contracts.compile do
        compute :price, returns: Integer do
          called = true
          0
        end
        input :zip, Zip
        output :price, Integer
      end
      expect { contracts.execute(graph, inputs: { zip: "bad" }) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.path).to eq([:zip])
        expect(error.violation.rule).to eq(:digits)
        expect(error.message).not_to include("bad")
      end
      expect(called).to be(false)
    end

    it "preserves exact keys of raw candidates instead of deep-symbolizing them" do
      graph = contracts.compile do
        input :criteria, Criteria
        output :criteria, Criteria
      end
      expect { contracts.execute(graph, inputs: { criteria: { "zip" => "10001" } }) }
        .to raise_error(Igniter::Types::AdmissionError, /missing_field/)
    end

    it "rechecks a bare scalar returned by Ruby, but not a direct output or an explanation" do
      checks = 0
      code = Class.new(Igniter::Scalar) do
        base String
        must(:present) do |value|
          checks += 1
          !value.empty?
        end
      end
      graph = contracts.compile do
        input :zip, code
        compute(:copy, returns: code) { |zip:| zip }
        output :copy, code
      end
      run = contracts.execute(graph, inputs: { zip: "01234" })
      2.times do
        expect(run.explain.fetch(:ports)).to eq(
          inputs: { zip: :admitted }, nodes: { copy: :admitted }, outputs: { copy: :reused }
        )
      end
      expect(checks).to eq(2)
    end

    it "distinguishes omitted inputs from admitted nil and rejects invalid nested outputs before consumers" do
      calls = []
      graph = contracts.compile do
        input :price, Igniter::Option[Integer]
        compute(:visits, returns: Result) { |price:| { tag: :ready, visits: [{ zip: price }] } }
        compute(:count, returns: Integer) { |visits:| calls << visits }
        output :count, Integer
      end
      expect { contracts.execute(graph, inputs: {}) }.to raise_error(Igniter::Types::AdmissionError, /missing_input/)
      expect { contracts.execute(graph, inputs: { price: nil }) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.path).to eq([:visits, :ready, :visits, 0, :zip])
      end
      expect(calls).to be_empty
    end

    it "validates raw early output replacements and skips the normal return" do
      env = contracts.with(Igniter::Contracts::FlowControlPack)
      graph = env.compile do
        input :zip, String
        finish(:stop, depends_on: :zip) { |zip:| { criteria: { zip: zip } } }
        compute(:criteria, returns: Criteria) { raise "skipped" }
        output :criteria, Criteria
      end
      expect(env.execute(graph, inputs: { zip: "10001" }).output(:criteria)).to be_a(Criteria)
      expect { env.execute(graph, inputs: { zip: "bad" }) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.path).to eq(%i[stop criteria zip])
      end
    end

    it "does not turn a broken producer into a type rejection or unwrap an admission" do
      graph = contracts.compile do
        input :zip, Zip
        compute(:criteria, returns: Criteria) { |zip:| Criteria.build(zip: zip) }
        output :criteria, Criteria
      end
      expect { contracts.execute(graph, inputs: { zip: "10001" }) }.to raise_error(Igniter::Types::AdmissionError, /wrong_type/)
      broken = contracts.compile do
        compute(:price, returns: Integer) { {}.fetch(:price) }
        output :price, Integer
      end
      expect { contracts.execute(broken, inputs: {}) }.to raise_error(KeyError)
    end
  end
end
