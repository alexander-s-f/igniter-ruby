# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe Igniter::Contract::Request do
  let(:runtime) { Igniter::Contracts.with }
  let(:events) { [] }
  let(:contract) do
    log = events
    text = Class.new(Igniter::Scalar) do
      base String
      must(:present) do |item|
        log << :checked
        !item.empty?
      end
    end
    Class.new(Igniter::Contract) do
      define do
        input :labels, Igniter::List[text]
        compute(:size, returns: Integer) do |labels:|
          log << :ran
          labels.size
        end
        output :size, Integer
      end
    end
  end

  it "admits once and runs only on demand, through the existing observer and explanation" do
    labels = [+"private"]
    request = contract.build("labels" => labels).value!
    labels.first.clear
    labels.clear
    expect(request).to be_frozen
    expect(request.inputs).to eq(labels: ["private"])
    expect(request.inputs[:labels].first).to be_frozen
    expect(request.inspect).not_to include("private")
    expect(request.describe).to eq(contract.describe)
    expect(events).to eq([:checked])

    trace = []
    2.times do
      run = runtime.execute(request, observer: trace.method(:<<))
      expect(run.output(:size)).to eq(1)
      expect(run.explain.dig(:ports, :inputs, :labels)).to eq(:reused)
    end
    expect(trace.count { |e| e[:node] == :size && e[:kind] == :compute && e[:status] == :completed }).to eq(2)
    expect(events).to eq(%i[checked ran ran])
  end

  it "preserves precise admission errors without executing a node" do
    expect(contract.build.violation.code).to eq(:missing_input)
    expect(contract.build(labels: [""]).violation.path).to eq([:labels, 0])
    expect { contract.build!(labels: [], extra: 1) }.to raise_error(Igniter::Types::AdmissionError, /unexpected_input/)
    expect(events).not_to include(:ran)
  end

  it "pins the admitted graph and rejects replacement inputs" do
    request = contract.build!(labels: ["one"])
    contract.define do
      input :size, Integer
      output :size, Integer
    end
    expect { runtime.execute(request, inputs: { size: 10 }) }.to raise_error(ArgumentError, /already owns/)
    expect(runtime.execute(request).output(:size)).to eq(1)
    expect(request.describe[:inputs]).to eq([:labels])
    expect(contract.execute(size: 10).output(:size)).to eq(10)
  end

  it "borrows the source until close and shares lazy reads across prepared requests" do
    schema = Class.new(Igniter::Source) { fact :count, Integer }
    result = Class.new(Igniter::Variant) { case_of :done, "Counted.", value: Integer }
    contract.profile = Igniter::Contracts.build_profile(Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack)
    contract.define do
      snapshot = input :snapshot, schema
      output :result, result do
        finish :done, inputs: { value: snapshot.count }
      end
    end
    provider = double
    request = schema.bind(provider) do |snapshot|
      first = contract.build!(snapshot: snapshot)
      second = contract.build!(snapshot: snapshot)
      expect(provider).to receive(:count).once.and_return(2)
      [first, second].each { |item| expect(runtime.execute(item).output(:result).value).to eq(2) }
      first
    end
    expect { runtime.execute(request) }.to raise_error(Igniter::Types::AdmissionError, /invalid_source/)
  end

  it "keeps a linear early return and the diagnostics of the captured profile" do
    contract.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)
    contract.define do
      input :value, Integer
      finish(:negative, depends_on: :value) { |value:| { size: 0 } if value.negative? }
      compute(:size, returns: Integer) { |value:| value }
      output :size, Integer
    end
    request = contract.build!(value: -1)
    contract.profile = Igniter::Contracts.default_profile
    run = runtime.execute(request)
    expect(run.output(:size)).to eq(0)
    expect(run.finished_by).to eq(:negative)
    expect(runtime.diagnose(run).section_names).to include(:flow)
    expect(Igniter::Contracts.diagnose(run).section_names).to include(:flow)
  end

  it "does not turn an inline effect or an untyped graph into a prepared value graph" do
    kernel = Igniter::Contracts.build_kernel
    kernel.effects.register(:store, ->(invocation:) { raise "unexpected #{invocation.class}" })
    contract.profile = kernel.finalize
    contract.define do
      input :id, Integer
      effect(:write, using: :store, depends_on: :id) { |id:| id }
      output :id, Integer
    end
    expect { contract.build!(id: 7) }.to raise_error(Igniter::Contracts::Error, /inline effects/)
    contract.define do
      input :id
      output :id
    end
    expect { contract.build!(id: 7) }.to raise_error(Igniter::Contracts::Error, /typed value graph/)
  end
end
