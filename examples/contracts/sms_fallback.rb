# frozen_string_literal: true

require_relative "../../packages/igniter-contracts/lib/igniter-contracts"

module IgniterExamples
  class PositiveInteger < Igniter::Scalar
    base Integer
    must(:positive, &:positive?)
  end

  class SmsReceipt < Igniter::Variant
    case_of :created, "The adapter recorded a fallback job, not proof of SMS delivery."
    case_of :existing, "The fallback job already exists."
    case_of :rejected, "The adapter declined the command."
  end

  class PlanSmsFallback < Igniter::Effect
    purpose "Plan an SMS fallback for this notification and failed attempt."
    input :notification_id, PositiveInteger
    input :source_attempt_id, PositiveInteger
    input :sequence, PositiveInteger
    output :receipt, SmsReceipt
  end

  # Model the planner's eligibility rules, not the worker that invokes it.
  class SmsFallback < Igniter::Contract
    self.profile = Igniter::Contracts.build_profile(Igniter::Contracts::FlowControlPack)

    class Notice < Igniter::Record
      field :notification_id, PositiveInteger
      field :employee_id, Igniter::Option[Integer]
      field :recipient_type, Symbol
      field :contacts, Igniter::List[Symbol]
    end

    class Attempt < Igniter::Record
      field :id, PositiveInteger
      field :notification_id, PositiveInteger
      field :transport, Symbol
      field :target_slot, Symbol
      field :status, Symbol
      field :sequence, PositiveInteger
    end

    class FallbackDecision < Igniter::Variant
      case_of :refused, "No fallback allowed for this recipient or attempt."
      case_of :request_sms, "An SMS fallback can be requested.", command: PlanSmsFallback.command_type
    end

    define do
      purpose "Decide whether a failed Telegram attempt qualifies for an SMS fallback."
      input :notice, Notice
      input :attempt, Attempt

      compute :command, returns: PlanSmsFallback.command_type do |attempt:|
        { notification_id: attempt.notification_id, source_attempt_id: attempt.id, sequence: attempt.sequence }
      end

      output :decision, FallbackDecision do
        finish :unreachable, outcome: :refused do |notice:|
          notice.employee_id.nil? || notice.recipient_type == :external || !notice.contacts.include?(:phone)
        end
        finish :wrong_notice, outcome: :refused do |notice:, attempt:|
          notice.notification_id != attempt.notification_id
        end
        finish :wrong_attempt, outcome: :refused do |attempt:|
          attempt.transport != :telegram || attempt.target_slot != :employee || attempt.status != :failed
        end
        finish :request_sms, inputs: [:command]
      end
    end
  end

  # Only the adapter knows the SMS route and owns deduplication across calls.
  class MemoryQueue
    attr_reader :jobs

    def initialize
      @jobs = {}
    end

    def call(command:)
      job = command.inputs.merge(transport: :twilio, target_slot: :notification_recipient).freeze
      key = job.fetch_values(:notification_id, :transport, :target_slot, :sequence).freeze
      return { tag: :existing } if jobs.key?(key)

      jobs[key] = job
      { tag: :created }
    end
  end
end

if $PROGRAM_NAME == __FILE__
  fallback = IgniterExamples::SmsFallback
  effect = IgniterExamples::PlanSmsFallback
  queue = IgniterExamples::MemoryQueue.new
  runtime = Igniter::Contracts.with
  notice = { notification_id: 7, employee_id: 4, recipient_type: :technician, contacts: [:phone] }
  attempt = { id: 21, notification_id: 7, sequence: 1, transport: :telegram, target_slot: :employee }
  accepted = fallback.execute(notice:, attempt: attempt.merge(status: :accepted))
  puts "Accepted Telegram: #{accepted.finished_by}, queued=#{queue.jobs.size}"

  request = fallback.build!(notice:, attempt: attempt.merge(status: :failed))
  decision = runtime.execute(request).output(:decision)
  puts "Decision: #{decision.tag}, queued=#{queue.jobs.size}"

  # Simulate a lost acknowledgment after the adapter recorded the job.
  runtime.bind(effect, lambda do |command:|
    queue.call(command:)
    raise IOError, "reply lost"
  end)
  lost = runtime.perform(decision.command)
  puts "Lost reply: #{lost.status}, queued=#{queue.jobs.size}"

  retry_runtime = Igniter::Contracts.with
  retry_runtime.bind(effect, queue)
  repeated = retry_runtime.perform(decision.command)
  puts "Explicit retry: #{repeated.receipt.tag}, queued=#{queue.jobs.size}"
end
