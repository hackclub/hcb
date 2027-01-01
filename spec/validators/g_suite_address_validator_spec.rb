# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAddressValidator do
  let(:g_suite) { create(:g_suite, domain: "example.com") }
  let(:g_suite_account) { create(:g_suite_account, g_suite:) }

  before do
    allow_any_instance_of(Partners::Google::GSuite::CreateUserAlias).to receive(:run).and_return(true)
  end

  {
    GSuiteAccount => ->(address) { build(:g_suite_account, g_suite:, address:) },
    GSuiteAlias   => ->(address) { build(:g_suite_alias, g_suite_account:, address:) },
  }.each do |model, build_record|
    describe "a new #{model}" do
      define_method(:record) { |address| instance_exec(address, &build_record) }

      ["jane", "Jane", "jane.d.doe", "jane_doe", "jane-doe", "o'neil", "7", "-jane_", "a" * model::MAX_USERNAME_LENGTH].each do |username|
        it "accepts #{username.truncate(20)}" do
          expect(record("#{username}@example.com")).to be_valid
        end
      end

      ["", ".jane", "jane.", "jane..doe", "jane doe", "jane+doe", "jane\n", "jäne", "\u212Aate", "jane@other.example.org", "a" * (model::MAX_USERNAME_LENGTH + 1)].each do |username|
        it "rejects #{username.truncate(30).inspect}" do
          new_record = record("#{username}@example.com")

          expect(new_record).not_to be_valid
          expect(new_record.errors[:address].size).to eq(1)
        end
      end

      ["jane@other.example.org", "jane@sub.example.com", "jane@notexample.com", "jane"].each do |address|
        it "rejects #{address}, which isn't on the domain" do
          new_record = record(address)

          expect(new_record).not_to be_valid
          expect(new_record.errors[:address]).to eq(["must be on the example.com domain"])
        end
      end
    end

    it "leaves an existing #{model} valid" do
      existing = instance_exec("jane@example.com", &build_record).tap(&:save!)
      existing.update_column(:address, "jane+old@old.example.com")

      expect(existing.reload).to be_valid
    end
  end
end
