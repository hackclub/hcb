# frozen_string_literal: true

require "rails_helper"

RSpec.describe DocumentPolicy, type: :policy do
  # Callers ask the letters and index? about the org, common_index? about the class.
  on_document = %i[show? new? create? edit? update? destroy? download? toggle_archive?]

  authz_equivalence(
    org: {
      "with an account number" => -> { authz_org.tap { allow(it).to receive(:account_number).and_return("123456789") } },
      "without one"            => -> { authz_org },
      "pending"                => -> { authz_org(aasm_state: "pending") },
      "unapproved"             => -> { authz_org(aasm_state: "unapproved").tap { allow(it).to receive(:account_number).and_return("123456789") } },
      "demo"                   => -> { authz_org(:demo_mode).tap { allow(it).to receive(:account_number).and_return("123456789") } },
    },
    asks: {
      "the org"               => %i[index? fiscal_sponsorship_letter? verification_letter?],
      "documents"             => %i[common_index?],
      "a document on the org" => on_document,
      "a document on no org"  => on_document,
    },
  ) do |event|
    {
      "the org"               => event,
      "documents"             => Document,
      "a document on the org" => Document.new(event:),
      "a document on no org"  => Document.new,
    }
  end
end
