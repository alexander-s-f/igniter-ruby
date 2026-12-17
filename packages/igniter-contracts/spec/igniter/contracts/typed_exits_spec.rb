# frozen_string_literal: true

require_relative "../../spec_helper"

module VisitOutcomes
  class Answer < Igniter::Variant
    case_of :none, "No visits."
    case_of :ready, "Ready.", offers: Igniter::NonEmptyList[Integer]
  end

  RSpec.describe "Typed exits" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::FlowControlPack) }

    it "supports implicit guard and terminal names, including empty payloads" do
      choice = Class.new(Igniter::Variant) do
        case_of :negative, "Below zero."
        case_of :ok, "At least zero."
      end
      graph = env.compile do
        input :number, Integer
        finish(:negative) { |number:| number.negative? }
        finish :ok
        output :answer, choice
      end
      expect(env.execute(graph, inputs: { number: -1 }).finished_by).to eq(:negative)
      expect(env.execute(graph, inputs: { number: 0 }).finished_by).to eq(:ok)
    end

    it "requires exact boolean guards; nil, truthy objects and exceptions never fall through" do
      calls = []
      [nil, "yes", { answer: :none }, 1, :error].each do |decision|
        graph = env.compile do
          finish :check, outcome: :none do
            raise KeyError, "broken" if decision == :error

            decision
          end
          compute(:offers, returns: Igniter::List[Integer]) { calls << :later }
          finish :ready, inputs: [:offers]
          output :answer, Answer
        end
        if decision == :error
          expect { env.execute(graph, inputs: {}) }.to raise_error(KeyError, /broken/)
        else
          expect { env.execute(graph, inputs: {}) }.to raise_error(Igniter::Contracts::Error, /true or false/)
        end
      end
      expect(calls).to be_empty
    end

    it "does not recheck list elements when refining a selected payload, even for a guarded exit" do
      calls = []
      amount = Class.new(Igniter::Scalar) do
        base Integer
        must(:valid) { |value| calls << value }
      end
      answer = Class.new(Igniter::Variant) do
        case_of :ready, "Available.", offers: Igniter::NonEmptyList[amount]
        case_of :none, "None."
      end
      run = env.run(inputs: { amounts: [0, 42] }) do
        amounts = input :amounts, Igniter::List[amount]
        finish(:selected, outcome: :ready, inputs: { offers: amounts }) { |amounts:| !amounts.empty? }
        finish :none
        output :answer, answer
      end
      expect(run.output(:answer).offers).to equal(run.state.fetch(:amounts))
      expect(run.output(:answer)).to be_frozen
      2.times { expect(run.explain.dig(:outcomes, :answer, :via)).to eq(:selected) }
      expect(calls).to eq([0, 42])
    end

    it "reports a failed refinement at the selected exit, never as a different outcome" do
      graph = env.compile do
        input :offers, Igniter::List[Integer]
        finish(:missing, outcome: :none) { false }
        finish :ready, inputs: [:offers]
        output :answer, Answer
      end
      expect { env.execute(graph, inputs: { offers: [] }) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.code).to eq(:empty_list)
        expect(error.violation.path).to eq(%i[ready answer ready offers])
      end
      expect(env.execute(graph, inputs: { offers: [1] }).output(:answer).tag).to eq(:ready)
    end

    it "does not let output options replace the compiler's routing checks" do
      expect do
        env.compile { output :answer, Answer, routed_outcomes: {}, routes: {} }
      end.to raise_error(ArgumentError, /reserved/)
    end

    it "rejects incompatible payloads, illegal result shapes and a second outcome table" do
      expect do
        env.compile do
          input :offers, Igniter::List[String]
          finish(:none) { false }
          finish :ready, inputs: [:offers]
          output :answer, Answer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /List\[String\].*NonEmptyList\[Integer\]/)
      expect do
        env.compile do
          finish :done, outcome: :ok
          output :answer, String
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /one variant output/)
      expect do
        env.compile do
          finish :done, outcome: :ok
          output :answer, Answer
          output :other, Answer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /one variant output/)
      expect do
        env.compile do
          input :offers, Igniter::List[Integer]
          finish(:none) { false }
          finish :ready, inputs: [:offers]
          output :answer, Answer do
            outcome :ready, "Stale text."
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /remove the output block/)
    end
  end
end
