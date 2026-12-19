# frozen_string_literal: true

require_relative "../../spec_helper"

module TypedEffectExample
  class Receipt < Igniter::Variant
    case_of :created, "Queued.", id: Integer
    case_of :rejected, "Not allowed."
  end

  class Enqueue < Igniter::Effect
    purpose "Queue one item."
    input :key, String
    output :receipt, Receipt
  end

  RSpec.describe Igniter::Effect do
    let(:runtime) { Igniter::Contracts.with }
    let(:command) { Enqueue.build!(key: "private input") }
    let(:calls) { [] }
    let(:adapter) do
      lambda { |command:|
        calls << command
        { tag: :created, id: 1 }
      }
    end

    it "describes the command and its receipt through one type catalog, without an adapter" do
      definition = Enqueue.describe
      expect(definition).to include(effect: Enqueue.name, purpose: "Queue one item.", inputs: { key: "String" },
                                    outputs: { receipt: Receipt.name })
      expect(definition.dig(:types, Receipt.name, :variants).keys).to eq(%i[created rejected])
      expect(command.describe).to eq(definition)
      expect(command.inputs).to eq(key: "private input")
      expect(command.inspect).not_to include("private input")
      expect(command).to be_a(Igniter::Record)
      expect(command.effect).to equal(Enqueue)
      expect(command).to be_frozen
      expect(Enqueue).not_to respond_to(:call, :execute)
      expect(Enqueue.build(key: 1).violation.path).to eq([:key])
      expect { Enqueue.input(:later, Integer) }.to raise_error(Igniter::Types::DefinitionError, /sealed/)
    end

    it "rejects malformed definitions and bad bindings before calling an adapter" do
      bad = Class.new(Igniter::Effect) { input :id, Integer }
      expect { bad.build!(id: 1) }.to raise_error(Igniter::Types::DefinitionError, /receipt/)
      expect { bad.output(:receipt, String) }.to raise_error(Igniter::Types::DefinitionError, /record or variant/)
      expect { Enqueue.output(:receipt, Receipt) }.to raise_error(Igniter::Types::DefinitionError)
      expect { runtime.bind(Enqueue, ->(payload:) { calls << payload }) }.to raise_error(ArgumentError, /command:/)
      expect { runtime.bind(Receipt, adapter) }.to raise_error(ArgumentError, /effect definition/)
      expect { runtime.perform(command) }.to raise_error(Igniter::Contracts::UnknownEffectError)
      expect(calls).to be_empty
    end

    it "dispatches only the exact command type in the bound environment" do
      copy = runtime.dup
      copy.bind(Enqueue, adapter)
      other = Class.new(Igniter::Effect) do
        input :key, String
        output :receipt, Receipt
      end
      expect { runtime.perform(command) }.to raise_error(Igniter::Contracts::UnknownEffectError)
      expect { copy.perform(other.build!(**command.inputs)) }.to raise_error(Igniter::Contracts::UnknownEffectError)
      expect { copy.bind(Enqueue, adapter) }.to raise_error(Igniter::Contracts::DuplicateRegistrationError)
      expect { copy.perform(command.inputs) }.to raise_error(ArgumentError)
      expect { copy.execute(command) }.to raise_error(ArgumentError)
      expect(calls).to be_empty
      result = copy.perform(command)
      expect(result.status).to eq(:completed)
      expect(result.receipt).to eq(Receipt.build!(tag: :created, id: 1))
      expect(result.report).to eq(effect: Enqueue.name, status: :completed, failure: nil)
      expect(result.report).to be_frozen
      expect(calls).to eq([command])
    end

    it "accepts an already admitted rejection without mistaking it for a failed dispatch" do
      receipt = Receipt.build!(tag: :rejected)
      runtime.bind(Enqueue, lambda { |command:|
        calls << command
        receipt
      })
      result = runtime.perform(command)
      expect(result.receipt).to equal(receipt)
      expect(result.status).to eq(:completed)
      expect(calls.size).to eq(1)
    end

    it "keeps a lost or invalid acknowledgement indeterminate and never repeats the call on inspection" do
      failures = {
        adapter: -> { raise IOError, "private message" },
        receipt: -> { { tag: :created, id: "private output" } }
      }
      failures.each do |phase, reply|
        env = Igniter::Contracts.with
        env.bind(Enqueue, lambda { |command:|
          calls << command
          reply.call
        })
        result = env.perform(command)
        expect(result.receipt).to be_nil
        expect(result.status).to eq(:indeterminate)
        2.times do
          expect(result.report[:failure]).to be_frozen
          expect(result.report[:failure][:phase]).to eq(phase)
          expect(result.report.inspect).not_to include("private")
        end
      end
      expect(calls).to eq([command, command])
    end
  end
end
