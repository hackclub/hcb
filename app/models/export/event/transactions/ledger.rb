# frozen_string_literal: true

# == Schema Information
#
# Table name: exports
#
#  id              :bigint           not null, primary key
#  parameters      :jsonb
#  type            :text
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  requested_by_id :bigint
#
# Indexes
#
#  index_exports_on_requested_by_id  (requested_by_id)
#
# Foreign Keys
#
#  fk_rails_...  (requested_by_id => users.id)
#
class Export
  module Event
    module Transactions
      class Ledger < Export
        store_accessor :parameters, :event_id, :public_only
        def async?
          event.canonical_transactions.size > 300
        end

        def label
          "Ledger export for #{event.name}"
        end

        def filename
          "#{event.slug}_transactions_#{Time.now.strftime("%Y%m%d%H%M")}.ledger"
        end

        def mime_type
          "text/ledger"
        end

        def content
          journal = ::LedgerJournal::Journal.new
          event.canonical_transactions.order("date desc").each do |ct|
            clean_amount = public_only && ct.likely_account_verification_related? ? 0 : ct.amount_cents

            if ct.amount_cents <= 0
              hcb_code = ct.local_hcb_code
              merchant = ct.raw_stripe_transaction&.stripe_transaction&.[]("merchant_data")
              category = "Transfer"
              metadata = {}
              if merchant && !public_only
                category = merchant["category"].humanize.titleize.delete(" ")
                metadata[:merchant] = merchant
                metadata[:comments] = ct.local_hcb_code.all_comments.not_admin_only.pluck(:content) unless public_only && ct.local_hcb_code.all_comments.count.zero?
              elsif merchant
                category = "CardCharge"
              end
              journal.transactions << ::LedgerJournal::Transaction.new(
                date: ct.date,
                payee: clean_payee(ct.local_hcb_code.memo),
                metadata:,
                postings: [
                  ::LedgerJournal::Posting.new(account: "Expenses:#{category}", currency: "USD", amount: BigDecimal(clean_amount, 2) / 100)
                ]
              )
            else
              income_type = "Transfer"
              hcb_code = ct.local_hcb_code
              if hcb_code.donation?
                income_type = "Donation"
              elsif hcb_code.invoice?
                income_type = "Invoice"
              end
              journal.transactions << ::LedgerJournal::Transaction.new(
                date: ct.date,
                payee: clean_payee(ct.local_hcb_code.memo),
                postings: [
                  ::LedgerJournal::Posting.new(account: "Income:#{income_type}", currency: "USD", amount: BigDecimal(clean_amount, 2) / 100)
                ]
              )
            end
          end
          return journal.to_s
        end

        private

        def event
          @event ||= ::Event.find(event_id)
        end

        # The payee is written as is, so a line break in a memo (e.g. from a
        # donor's name) would let it add its own transactions or directives.
        def clean_payee(memo)
          memo.gsub(/[[:cntrl:][:space:]]+/, " ").strip
        end

      end
    end
  end

end
