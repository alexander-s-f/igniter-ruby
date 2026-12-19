# frozen_string_literal: true

require "spec_helper"
require_relative "../../examples/contracts/basic_pricing"
require_relative "../../examples/contracts/zip_coverage"
require_relative "../../examples/contracts/technician_day"
require_relative "../../examples/contracts/sms_fallback"

RSpec.describe IgniterExamples::BasicPricing do
  it "distinguishes missing from zero, giving explicit cents priority" do
    expect(described_class.execute(cents: nil, major_units: " ").output(:price).tag).to eq(:missing)
    price = described_class.execute(cents: "0", major_units: "9.999").output(:price)
    expect(price.to_h).to eq(tag: :priced, value: 0)
  end

  it "explains two refusals as distinct paths and never converts rejected text" do
    expect(described_class.describe.dig(:outcomes, :price, :invalid, :via)).to eq(%i[invalid_cents invalid_amount])
    { invalid_cents: ["01", "1.00"], invalid_amount: [nil, "9.999"] }.each do |route, (cents, major_units)|
      run = described_class.execute(cents:, major_units:)
      expect(run.output(:price).tag).to eq(:invalid)
      expect(run.finished_by).to eq(route)
      expect(run.explain[:skipped]).to include(:value)
    end
  end
end

RSpec.describe IgniterExamples::ZipCoverage do
  it "counts distinct companies, preserves leading zeros and breaks ties numerically" do
    rows = [1, 1, 10, 2].map { |id| { company_id: id, zip: "01234" } }
    report = described_class.execute(rows:, company_ids: [1, 4]).output(:report)

    expect(report.network_zip_count).to eq(1)
    expect(report.companies.fetch(4).zip_count).to eq(0)
    company = report.companies.fetch(1)
    expect(company.shared_zips).to eq(["01234"])
    expect(company.two_plus_alternative_zip_count).to eq(1)
    expect(company.peers.map(&:company_id)).to eq([2, 10])
  end
end

RSpec.describe IgniterExamples::TechnicianDay do
  it "explains why the same free slot can be a reopening or an ordinary change" do
    { saturated: :reopened, closed: :state_changed }.each do |from, kind|
      run = described_class.execute(previous: { tag: from }, slots: [:available])
      expect(run.output(:transition).tag).to eq(kind)
      child = run.explain[:steps].find { |step| step[:node] == :state }
      expect(child.dig(:child, :finished_by)).to eq(:open)
    end
  end

  it "does not classify an unrecognized slot as closed" do
    expect { described_class.execute(previous: nil, slots: [:unknown]) }
      .to raise_error(Igniter::Types::AdmissionError, /known_slot_state/)
  end
end

RSpec.describe IgniterExamples::SmsFallback do
  let(:queue) { IgniterExamples::MemoryQueue.new }
  let(:effect) { IgniterExamples::PlanSmsFallback }
  let(:runtime) { Igniter::Contracts.with }
  let(:notice) { { notification_id: 7, employee_id: 4, recipient_type: :technician, contacts: [:phone] } }
  let(:attempt) { { id: 21, notification_id: 7, sequence: 1, transport: :telegram, target_slot: :employee, status: :failed } }
  let(:request) { described_class.build!(notice:, attempt:) }
  let(:command) { runtime.execute(request).output(:decision).command }

  it "does not materialize a command for any refusal" do
    [
      [:unreachable, notice.merge(recipient_type: :external), attempt],
      [:wrong_notice, notice, attempt.merge(notification_id: 8)],
      [:wrong_attempt, notice, attempt.merge(status: :indeterminate)]
    ].each do |route, recipient, source|
      run = described_class.execute(notice: recipient, attempt: source)
      expect(run.output(:decision).to_h).to eq(tag: :refused)
      expect(run.finished_by).to eq(route)
      expect(run.explain[:skipped]).to include(:command)
    end
  end

  it "builds the same typed command as the effect without performing it, even when bound" do
    runtime.bind(effect, queue)
    expected = effect.build!(notification_id: 7, source_attempt_id: 21, sequence: 1)
    expect(command).to eq(expected)
    expect(command.effect).to equal(effect)
    expect(described_class.call(notice:, attempt:).result.decision.command).to eq(command)
    expect(described_class.execution_report(notice:, attempt:).explain[:finished_by]).to eq(:request_sms)
    expect(queue.jobs).to be_empty

    performed = runtime.perform(command)
    expect(performed.status).to eq(:completed)
    expect(performed.receipt).to be_a(IgniterExamples::SmsReceipt)
    expect(performed.receipt.tag).to eq(:created)
    expect(queue.jobs.keys).to eq([[7, :twilio, :notification_recipient, 1]])
  end

  it "distinguishes a refusal by the adapter from both an ineligible attempt and a lost response" do
    current_attempt_id = 22
    runtime.bind(effect, lambda do |command:|
      next { tag: :rejected } unless command.source_attempt_id == current_attempt_id

      queue.call(command:)
    end)
    performed = runtime.perform(command)
    expect(performed.status).to eq(:completed)
    expect(performed.receipt.tag).to eq(:rejected)
    expect(queue.jobs).to be_empty
  end

  it "records a lost response without assuming rollback or repeating the effect on inspection" do
    calls = 0
    runtime.bind(effect, lambda do |command:|
      calls += 1
      queue.call(command:)
      raise IOError, "reply lost"
    end)

    lost = runtime.perform(command)
    expect(lost.receipt).to be_nil
    expect(lost.status).to eq(:indeterminate)
    expect(lost.report[:failure]).to include(error_class: "IOError")
    expect(lost.report.inspect).not_to include("reply lost")
    expect(calls).to eq(1)
    expect(queue.jobs.size).to eq(1)

    retry_runtime = Igniter::Contracts.with
    retry_runtime.bind(effect, queue)
    expect(retry_runtime.perform(command).receipt.tag).to eq(:existing)
    expect(queue.jobs.size).to eq(1)
  end
end
