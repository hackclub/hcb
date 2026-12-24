# frozen_string_literal: true

require "rails_helper"

RSpec.describe BankAccount, type: :model do
  let_it_be(:bank_account) { create(:bank_account) }

  it "is valid" do
    expect(bank_account).to be_valid
  end

  describe "#admin_status_color" do
    it "maps the three sync states onto row shades" do
      account = described_class.new

      allow(account).to receive(:should_sync_v2?).and_return(false)
      expect(account.admin_status_color).to be_nil

      allow(account).to receive_messages(should_sync_v2?: true, failing?: true)
      expect(account.admin_status_color).to eq("shade-red")

      allow(account).to receive(:failing?).and_return(false)
      expect(account.admin_status_color).to eq("shade-cyan")
    end
  end
end
