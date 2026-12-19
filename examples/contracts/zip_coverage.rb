# frozen_string_literal: true

require_relative "../../packages/igniter-contracts/lib/igniter-contracts"

module IgniterExamples
  class ZipCoverage < Igniter::Contract
    class Row < Igniter::Record
      field :company_id, Integer
      field :zip, String
    end

    class Peer < Igniter::Record
      field :company_id, Integer
      field :shared_zip_count, Integer
      field :zip_count, Integer
    end

    class Company < Igniter::Record
      field :zip_count, Integer
      field :unique_zips, Igniter::List[String]
      field :shared_zips, Igniter::List[String]
      field :one_alternative_zip_count, Integer
      field :two_plus_alternative_zip_count, Integer
      field :peers, Igniter::List[Peer]
    end

    class Report < Igniter::Record
      field :network_zip_count, Integer
      field :companies, Igniter::Map[Integer, Company]
    end

    define do
      purpose "Show where a company has no backup in one campaign and trade."
      rule :by_zip, "Several technicians from the same company count as one provider."
      rule :report, "Include members with no coverage. Rank peers by shared ZIPs, then company ID."

      input :rows, Igniter::List[Row]
      input :company_ids, Igniter::List[Integer]

      compute :by_zip, returns: Igniter::Map[String, Igniter::List[Integer]] do |rows:|
        rows.group_by(&:zip).transform_values { |group| group.map(&:company_id).uniq }
      end

      compute :report, returns: Report do |by_zip:, company_ids:|
        by_company = company_ids.to_h { |id| [id, []] }
        by_zip.each { |zip, ids| ids.each { |id| (by_company[id] ||= []) << zip } }

        companies = by_company.to_h do |id, zips|
          unique, shared = zips.sort.partition { |zip| by_zip.fetch(zip).one? }
          one_backup = shared.count { |zip| by_zip.fetch(zip).size == 2 }
          overlap = shared.flat_map { |zip| by_zip.fetch(zip) }.tally
          overlap.delete(id)
          peers = overlap.sort_by { |peer, count| [-count, peer] }.map do |peer, count|
            { company_id: peer, shared_zip_count: count, zip_count: by_company.fetch(peer).size }
          end
          [id, { zip_count: zips.size, unique_zips: unique, shared_zips: shared, peers:,
                 one_alternative_zip_count: one_backup, two_plus_alternative_zip_count: shared.size - one_backup }]
        end
        { network_zip_count: by_zip.size, companies: }
      end

      output :report, Report
    end
  end
end

if $PROGRAM_NAME == __FILE__
  rows = [
    { company_id: 1, zip: "01234" }, { company_id: 1, zip: "01234" },
    { company_id: 1, zip: "12000" }, { company_id: 2, zip: "12000" },
    { company_id: 1, zip: "13000" }, { company_id: 2, zip: "13000" },
    { company_id: 3, zip: "13000" }, { company_id: 3, zip: "14000" }
  ]
  report = IgniterExamples::ZipCoverage.execute(rows:, company_ids: [1, 2, 3, 4]).output(:report)
  puts "Network: #{report.network_zip_count} ZIPs"
  report.companies.each do |id, company|
    puts "Company #{id}: #{company.unique_zips.size} unique, #{company.shared_zips.size} shared"
  end
end
