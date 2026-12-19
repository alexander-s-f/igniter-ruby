# frozen_string_literal: true

require_relative "../../packages/igniter-contracts/lib/igniter-contracts"
require_relative "../../packages/igniter-extensions/lib/igniter/extensions/contracts/compose_pack"

module IgniterExamples
  # Compare ordered observations of the same technician and local service day.
  # The caller checks identity and time; nil slots mean reconstruction is incomplete.
  class TechnicianDay < Igniter::Contract
    class Slot < Igniter::Scalar
      OCCUPIED = %i[scheduled offer_reserved external_busy].freeze
      STATES = (OCCUPIED + %i[available past off_schedule day_off]).freeze

      base Symbol
      must(:known_slot_state) { |state| STATES.include?(state) }
    end

    Slots = Igniter::Option[Igniter::List[Slot]]

    class State < Igniter::Variant
      case_of :incomplete, "The slot map cannot be reconstructed."
      case_of :empty, "No slots configured."
      case_of :open, "At least one slot is available."
      case_of :expired, "Every slot is in the past."
      case_of :saturated, "No free slots and at least one occupied slot."
      case_of :closed, "No free slots and no occupied slots."
    end

    class Capacity < Igniter::Contract
      self.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)

      define do
        input :slots, Slots

        output :state, State do
          finish(:incomplete) { |slots:| slots.nil? }
          finish(:empty) { |slots:| slots.empty? }
          finish(:open) { |slots:| slots.include?(:available) }
          finish(:expired) { |slots:| slots.all?(:past) }
          finish(:saturated) { |slots:| slots.intersect?(Slot::OCCUPIED) }
          finish :closed
        end
      end
    end

    class Transition < Igniter::Variant
      case_of :initial, "First observation.", state: State
      case_of :saturated, "Open capacity became saturated.", state: State
      case_of :reopened, "Saturated capacity became available.", state: State
      case_of :unchanged, "Capacity state did not change.", state: State
      case_of :state_changed, "Another change of state.", state: State
    end

    self.profile = Igniter::Contracts.build_profile(
      Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack
    )

    define do
      purpose "Recognize saturation and reopening without confusing a closed day with a full one."
      input :previous, Igniter::Option[State]
      slots = input :slots, Slots
      compute(:state, Capacity, slots:)

      output :transition, Transition do
        finish(:initial, inputs: [:state]) { |previous:| previous.nil? }
        finish(:saturated, inputs: [:state]) { |previous:, state:| previous.tag == :open && state.tag == :saturated }
        finish(:reopened, inputs: [:state]) { |previous:, state:| previous.tag == :saturated && state.tag == :open }
        finish(:unchanged, inputs: [:state]) { |previous:, state:| previous.tag == state.tag }
        finish :state_changed, inputs: [:state]
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  previous = nil
  [%i[available scheduled], %i[offer_reserved scheduled], %i[available scheduled]].each do |slots|
    transition = IgniterExamples::TechnicianDay.execute(previous:, slots:).output(:transition)
    puts "#{transition.state.tag}: #{transition.tag}"
    previous = transition.state
  end
end
