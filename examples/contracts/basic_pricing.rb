# frozen_string_literal: true

require_relative "../../packages/igniter-contracts/lib/igniter-contracts"

module IgniterExamples
  # The two optional text inputs of a price form, not a currency converter.
  class BasicPricing < Igniter::Contract
    self.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)

    class Cents < Igniter::Scalar
      base Integer
      must(:nonnegative) { |value| value >= 0 }
    end

    class Price < Igniter::Variant
      case_of :missing, "No price entered."
      case_of :invalid, "Invalid cents or decimal amount. Do not round or fall back."
      case_of :priced, "A known price, including zero.", value: Cents
    end

    define do
      purpose "Accept exact prices without rounding or treating a missing price as free."
      rule :value, "Explicit cents take precedence over the decimal amount."

      input :cents, Igniter::Option[String]
      input :major_units, Igniter::Option[String]

      compute(:amount, returns: String) { |major_units:| major_units.to_s.strip }
      compute :value, returns: Cents do |cents:, amount:|
        next Integer(cents, 10) if cents

        whole, fraction = amount.split(".")
        whole.to_i * 100 + fraction.to_s.ljust(2, "0").to_i
      end

      output :price, Price do
        finish(:invalid_cents, outcome: :invalid) { |cents:| !cents.nil? && !cents.match?(/\A(?:0|[1-9][0-9]*)\z/) }
        finish(:missing) { |cents:, amount:| cents.nil? && amount.match?(/\A[[:space:]]*\z/) }
        finish :invalid_amount, outcome: :invalid do |cents:, amount:|
          cents.nil? && !amount.match?(/\A[0-9]+(?:\.[0-9]{1,2})?\z/)
        end
        finish :priced, inputs: [:value]
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  [[nil, "89.90"], ["0", "not used"], [nil, ""], [nil, "9.999"]].each do |cents, major_units|
    run = IgniterExamples::BasicPricing.execute(cents:, major_units:)
    price = run.output(:price)
    label = price.tag == :priced ? "#{price.value} cents" : price.tag
    puts "#{label} via #{run.finished_by}"
  end
end
