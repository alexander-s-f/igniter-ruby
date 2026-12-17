# frozen_string_literal: true

require_relative "../../../spec_helper"

RSpec.describe "Flow control across graph boundaries" do
  let(:environment) do
    Igniter::Contracts.with(Igniter::Contracts::FlowControlPack, Igniter::Extensions::Contracts::ComposePack,
                            Igniter::Extensions::Contracts::IncrementalPack, Igniter::Extensions::Contracts::SagaPack)
  end

  it "finishes only the current child; the caller can keep computing" do
    result = environment.run(inputs: {}) do
      compose :child do
        finish(:cached) { { amount: 5 } }
        compute(:amount) { raise "not expected" }
        output :amount
      end
      compute(:total, depends_on: :child) { |child:| child.output(:amount) * 2 }
      output :total
    end
    expect(result.output(:total)).to eq(10)
    expect(result.finished_by).to be_nil
    expect(result.state[:child].finished_by).to eq(:cached)
  end

  it "rejects unsupported executors before any work" do
    calls = []
    graph = environment.compile do
      compute(:before) { calls << :before }
      finish(:stop) { { value: nil } }
      const :value, 1
      output :value
    end
    expect do
      Igniter::Extensions::Contracts::IncrementalPack.session(environment, compiled_graph: graph)
    end.to raise_error(Igniter::Contracts::Error, /Incremental.*finish/)
    expect do
      Igniter::Extensions::Contracts::SagaPack.run(environment, compiled_graph: graph, inputs: {}, compensations: {})
    end.to raise_error(Igniter::Contracts::Error, /Saga.*finish/)
    expect(calls).to be_empty
  end
end
