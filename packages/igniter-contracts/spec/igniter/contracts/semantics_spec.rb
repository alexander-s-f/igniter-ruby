# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

RSpec.describe "Contract semantics" do
  it "describes the compiled interface without running decisions, computations or effects" do
    kernel = Igniter::Contracts.build_kernel(Igniter::Contracts::FlowControlPack)
    kernel.effects.register(:notify, ->(invocation:) { raise "effect executed: #{invocation}" })
    contract = Class.new(Igniter::Contract)
    contract.profile = kernel.finalize
    contract.define do
      purpose "Offer a visit."
      rule :check, "Require coverage."
      input :zip
      compute(:check, depends_on: :zip) { raise "checked" }
      finish(:outside, depends_on: :check) { raise "decided" }
      effect(:state, using: :notify) { raise "payload built" }
      output :state do
        outcome :ready, "A visit is available."
        outcome :unavailable, "Outside our area.", via: :outside
      end
    end

    description = contract.describe
    expect(description).to include(inputs: [:zip], outputs: [:state], purpose: "Offer a visit.",
                                   rules: { check: "Require coverage." })
    expect(description.dig(:outcomes, :state)).to eq(
      ready: { description: "A visit is available." },
      unavailable: { description: "Outside our area.", via: :outside }
    )
    expect(contract.compile.operations.map(&:kind)).to eq(%i[input compute finish effect output])
    expect(JSON.generate(description)).not_to match(/Proc|notify|callable|0x/)
  end

  it "preserves descriptions through validation reports, without sharing mutable text" do
    label = +"What it does"
    report = Igniter::Contracts.validation_report do
      purpose label
      const :value, 2
      output :value
    end
    label.clear
    graph = report.to_compiled_graph
    expect(graph.describe[:purpose]).to eq("What it does")
    expect(graph.describe[:purpose]).to be_frozen
    expect(graph.to_h.dig(:semantics, :purpose)).to eq("What it does")
    expect(Igniter::Contracts.execute(graph, inputs: {}).output(:value)).to eq(2)
  end

  it "reports stale rules and exit links at compile time" do
    report = Igniter::Contracts.validation_report do
      rule :removed, "Old name."
      const :state, :ready
      output :state do
        outcome :ready, "Found.", via: :state
      end
    end
    expect(report.findings.map(&:code)).to contain_exactly(:unknown_rule_node, :unknown_outcome_exit)
  end

  it "rejects empty or duplicate descriptions instead of silently overwriting them" do
    expect { Igniter::Contracts.compile { purpose "  " } }.to raise_error(ArgumentError, /purpose/)
    expect do
      Igniter::Contracts.compile do
        input :value
        rule :value, "First."
        rule :value, "Second."
      end
    end.to raise_error(ArgumentError, /duplicate rule/)
    expect do
      Igniter::Contracts.compile do
        input :state
        output :state do
          outcome :ready, "First."
          outcome :ready, "Second."
        end
      end
    end.to raise_error(ArgumentError, /duplicate outcome/)
  end

  it "keeps plain contracts usable and invalidates the description on redefine" do
    contract = Class.new(Igniter::Contract)
    contract.define do
      purpose "First version"
      input :old
      output :old
    end
    expect(contract.describe[:purpose]).to eq("First version")
    contract.define do
      input :new
      output :new
    end
    expect(contract.describe).to include(inputs: [:new], outputs: [:new], rules: {}, outcomes: {}, purpose: nil)
    expect(contract.compile.to_h).not_to have_key(:semantics)
  end
end
