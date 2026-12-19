# frozen_string_literal: true

module IgniterExamples
  Example = Struct.new(:id, :question, :expected_fragments) do
    def full_path = File.join(__dir__, "#{id}.rb")
    def command_args = []
    def timeout = 10
  end

  def self.smoke
    [
      Example.new("contracts/basic_pricing", "Is the price missing, free or invalid?",
                  ["8990 cents via priced", "0 cents via priced", "missing via missing", "invalid via invalid_amount"]),
      Example.new("contracts/zip_coverage", "Where is there no backup provider?",
                  ["Network: 4 ZIPs", "Company 1: 1 unique, 2 shared", "Company 4: 0 unique, 0 shared"]),
      Example.new("contracts/technician_day", "Did a full day reopen?",
                  ["open: initial", "saturated: saturated", "open: reopened"]),
      Example.new("contracts/sms_fallback", "Does a repeated failure create a second job?",
                  ["Accepted Telegram: wrong_attempt, queued=0", "Decision: request_sms, queued=0",
                   "Lost reply: indeterminate, queued=1", "Explicit retry: existing, queued=1"])
    ]
  end
end
