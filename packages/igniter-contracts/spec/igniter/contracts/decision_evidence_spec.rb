# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

RSpec.describe "Decision evidence" do
  it "records only declared rejection counts while filtering, without replay or mutation" do
    calls = []
    description = +"Already occupied."
    contract = Class.new(Igniter::Contract)
    contract.define do
      rule :free, "Offer free windows.", observe: :count
      input :windows
      compute :free, depends_on: :windows, rejects: { busy: description, past: "Expired." } do |windows:, evidence:|
        windows.select do |window|
          calls << window
          next evidence.reject(:busy) if window.start_with?("private")

          true
        end
      end
      output :free
    end

    expect(contract.describe[:rejections]).to eq(free: { busy: "Already occupied.", past: "Expired." })
    expect(calls).to be_empty
    description.clear
    windows = %w[private1 private2 public]
    run = contract.execute(windows: windows)
    expect(run.output(:free)).to eq(["public"])
    windows.clear
    step = run.explain[:steps].first
    expect(step[:count]).to eq(1)
    expect(step[:rejections]).to eq(busy: { count: 2, description: "Already occupied." })
    expect { step[:rejections][:busy][:count] = 90 }.to raise_error(FrozenError)
    expect(JSON.generate(run.explain)).not_to match(/private|public|Expired/)
    expect(contract.execute(windows: []).explain[:steps].first[:rejections]).to eq({})
    expect(run.explain[:steps].first[:rejections][:busy][:count]).to eq(2)
    expect(calls).to eq(%w[private1 private2 public])
  end

  it "does not attribute undeclared reasons or expose rejected data in diagnostics" do
    expect do
      Igniter::Contracts.with.run(inputs: {}) do
        compute(:choice, rejects: { busy: "Busy." }) { |evidence:| evidence.reject("private value") }
        output :choice
      end
    end.to raise_error(Igniter::Contracts::Error) { |error|
      expect(error.message).to include("choice", "undeclared")
      expect(error.message).not_to include("private")
    }
  end

  it "validates declarations and reserves evidence only for instrumented computes" do
    [nil, {}, [:busy], { "busy" => "Busy." }, { busy: " " }].each do |reasons|
      expect do
        Igniter::Contracts.compile do
          compute(:choice, rejects: reasons) { 1 }
        end
      end.to raise_error(ArgumentError, /reject/)
    end
    expect do
      Igniter::Contracts.compile do
        input :evidence
        compute(:choice, depends_on: :evidence, rejects: { busy: "Busy." }) { 1 }
      end
    end.to raise_error(ArgumentError, /evidence/)
    expect do
      Igniter::Contracts.compile { input :value, rejects: { busy: "Busy." } }
    end.to raise_error(ArgumentError, /compute/)
    expect do
      Igniter::Contracts.compile { compute :value, using: Object.new, rejects: { busy: "Busy." } }
    end.to raise_error(ArgumentError, /rejects/)
    run = Igniter::Contracts.with.run(inputs: { evidence: 4 }) do
      input :evidence
      compute(:choice, depends_on: :evidence) { |evidence:| evidence }
      output :choice
    end
    expect(run.output(:choice)).to eq(4)
    expect(run.explain[:steps].first).not_to have_key(:rejections)
  end
end
