# frozen_string_literal: true

require_relative "../../packages/igniter-contracts/lib/igniter-contracts"

module IgniterExamples
  class SmsFallback < Igniter::Contract
    class Notice < Igniter::Record
      field :notification_id, Integer
      field :employee_id, Igniter::Option[Integer]
      field :recipient_type, Symbol
      field :contacts, Igniter::List[Symbol]
    end

    class Attempt < Igniter::Record
      field :notification_id, Integer
      field :transport, Symbol
      field :target_slot, Symbol
      field :status, Symbol
      field :sequence, Integer
    end

    class Result < Igniter::Variant
      case_of :refused, "No fallback allowed for this recipient or attempt."
      case_of :requested, "Requested a fallback, not proof of a new job or delivery."
    end

    # This adapter, not graph execution, owns deduplication across calls.
    class MemoryQueue
      attr_reader :jobs

      def initialize
        @jobs = {}
      end

      def call(invocation:)
        job = invocation.payload
        key = job.fetch_values(:notification_id, :transport, :target_slot, :sequence)
        jobs[key] ||= job
      end
    end

    def self.profile_for(queue)
      kernel = Igniter::Contracts.build_kernel(Igniter::Contracts::FlowControlPack)
      kernel.effects.register(:request_sms, queue)
      kernel.finalize
    end

    define do
      purpose "Request an SMS fallback only after a failed Telegram attempt for the same employee notice."
      input :notice, Notice
      input :attempt, Attempt

      # An effect runs in declaration order. Refuse before reaching it.
      finish :unreachable, outcome: :refused do |notice:|
        notice.employee_id.nil? || notice.recipient_type == :external || !notice.contacts.include?(:phone)
      end
      finish :wrong_notice, outcome: :refused do |notice:, attempt:|
        notice.notification_id != attempt.notification_id
      end
      finish :wrong_attempt, outcome: :refused do |attempt:|
        attempt.transport != :telegram || attempt.target_slot != :employee || attempt.status != :failed
      end

      effect :fallback, using: :request_sms, depends_on: :attempt do |attempt:|
        { notification_id: attempt.notification_id, transport: :twilio,
          target_slot: :notification_recipient, sequence: attempt.sequence }
      end
      finish :requested
      output :result, Result
    end
  end
end

if $PROGRAM_NAME == __FILE__
  fallback = IgniterExamples::SmsFallback
  queue = fallback::MemoryQueue.new
  profile = fallback.profile_for(queue)
  notice = { notification_id: 7, employee_id: 4, recipient_type: :technician, contacts: [:phone] }
  attempt = { notification_id: 7, sequence: 1, transport: :telegram, target_slot: :employee }
  sent = fallback.execute(notice:, attempt: attempt.merge(status: :sent), profile:)
  puts "Sent Telegram: #{sent.finished_by}, queued=#{queue.jobs.size}"

  # The adapter records a job but the caller never receives its acknowledgment.
  lost_reply = fallback.profile_for(lambda do |invocation:|
    queue.call(invocation:)
    raise IOError, "reply lost"
  end)
  failed = attempt.merge(status: :failed)
  report = fallback.execution_report(notice:, attempt: failed, profile: lost_reply)
  puts "Lost reply: #{report.failure.fetch(:kind)} failed, queued=#{queue.jobs.size}"

  repeated = fallback.execute(notice:, attempt: failed, profile:)
  puts "Explicit retry: #{repeated.finished_by}, queued=#{queue.jobs.size}"
end
