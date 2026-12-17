# frozen_string_literal: true

require_relative "../../../spec_helper"

RSpec.describe "Explaining a composed run" do
  it "captures the child's actual exit even when compose selects a single output" do
    calls = []
    env = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack)
    run = env.run(inputs: {}) do
      compose :nested, output: :total do
        purpose "Read a cached total."
        finish :cached do
          calls << :read
          { total: 7 }
        end
        compute(:total) { raise "not reached" }
        output :total
      end
      compute(:price, depends_on: :nested) { |nested:| nested * 2 }
      output :price
    end
    expect(run.output(:price)).to eq(14)
    expect(run.explain[:finished_by]).to be_nil
    child = run.explain[:steps].first.fetch(:child)
    expect(child[:purpose]).to eq("Read a cached total.")
    expect(child[:finished_by]).to eq(:cached)
    expect(child[:skipped]).to eq([:total])
    expect(calls).to eq([:read])
  end
end
