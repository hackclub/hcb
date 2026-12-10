# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::MoneyFlow do
  let(:event) { create(:event, name: "Hack Night") }

  # Categories live on the item's transactions, not on the item itself
  def add_item(linked_object_type, amount_cents, date: Date.current, settled: [], pending: [])
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    Array(settled).each { |slug| create(:canonical_transaction, ledger_item: item, category_slug: slug) }
    Array(pending).each { |slug| create(:canonical_pending_transaction, ledger_item: item, category_slug: slug) }
    # Attaching transactions refreshes the item's cached columns from them, so pin them afterwards
    item.update_columns(amount_cents:, datetime: date.in_time_zone, linked_object_type:, ct_count: 1)
    item
  end

  def run(**options)
    described_class.new(event, **options).run
  end

  def node_names(result, kind)
    result[:nodes].select { |node| node[:kind] == kind }.map { |node| node[:name] }
  end

  def link_value(result, from, to)
    source = result[:nodes].index { |node| node[:name] == from }
    target = result[:nodes].index { |node| node[:name] == to }
    result[:links].find { |link| link[:source] == source && link[:target] == target }&.dig(:value)
  end

  it "labels every linked object type" do
    expect(described_class::LABELS_BY_TYPE.keys).to match_array(Ledger::Item::LINKED_OBJECT_TYPES)
  end

  it "returns an empty graph when there are no transactions" do
    expect(run).to eq(nodes: [], links: [], money_in_cents: 0, money_out_cents: 0)
  end

  it "routes income through the event to expenses and the remaining balance" do
    add_item("Invoice", 1_000_00)
    add_item("AchTransfer", -300_00, settled: "rent")

    result = run

    expect(result[:money_in_cents]).to eq(1_000_00)
    expect(result[:money_out_cents]).to eq(300_00)
    expect(node_names(result, "hub")).to eq(["Hack Night"])
    expect(link_value(result, "Invoices", "Hack Night")).to eq(1_000.0)
    expect(link_value(result, "Hack Night", "Rent")).to eq(300.0)
    expect(link_value(result, "Hack Night", "Balance")).to eq(700.0)
  end

  it "draws from the balance when spending exceeds income" do
    add_item("Donation", 100_00)
    add_item("Wire", -250_00, settled: "rent")

    result = run

    expect(node_names(result, "balance")).to eq(["Balance"])
    expect(link_value(result, "Balance", "Hack Night")).to eq(150.0)
    expect(link_value(result, "Hack Night", "Balance")).to be_nil
  end

  it "breaks income down by linked object type, merging types that share a label" do
    add_item("Check", 100_00)
    add_item("IncreaseCheck", 50_00)
    add_item("CardCharge", 25_00)

    result = run

    expect(node_names(result, "income")).to eq(["Checks", "Card refunds"])
    expect(link_value(result, "Checks", "Hack Night")).to eq(150.0)
    expect(link_value(result, "Card refunds", "Hack Night")).to eq(25.0)
  end

  it "breaks spending down by transaction category, whatever its linked object type" do
    add_item("Invoice", 1_000_00)
    add_item("CardCharge", -40_00, settled: "food-fun")
    add_item("AchTransfer", -60_00, settled: "food-fun")
    add_item("CardCharge", -150_00, settled: "travel")

    result = run

    expect(node_names(result, "expense")).to eq(["Travel", "Food / fun"])
    expect(link_value(result, "Hack Night", "Food / fun")).to eq(100.0)
    expect(link_value(result, "Hack Night", "Travel")).to eq(150.0)
  end

  it "counts an item's spending once however many transactions it has" do
    add_item("Invoice", 1_000_00)
    add_item("CardCharge", -40_00, settled: ["travel", "travel"])

    result = run

    expect(result[:money_out_cents]).to eq(40_00)
    expect(link_value(result, "Hack Night", "Travel")).to eq(40.0)
  end

  it "reads the category off pending transactions too" do
    add_item("Invoice", 1_000_00)
    add_item("CardCharge", -40_00, settled: "travel")
    add_item("CardCharge", -10_00, pending: "food-fun")

    result = run

    expect(link_value(result, "Hack Night", "Travel")).to eq(40.0)
    expect(link_value(result, "Hack Night", "Food / fun")).to eq(10.0)
  end

  it "shows spending without a category as Uncategorized" do
    add_item("Invoice", 1_000_00)
    add_item("AchTransfer", -200_00)
    add_item("Wire", -100_00, settled: "rent")

    result = run

    expect(node_names(result, "expense")).to eq(["Uncategorized", "Rent"])
    expect(link_value(result, "Hack Night", "Uncategorized")).to eq(200.0)
  end

  it "counts inflows and outflows of the same type on their own sides" do
    add_item("Invoice", 500_00)
    add_item("AchTransfer", -200_00, settled: "rent")
    add_item("AchTransfer", 50_00)

    result = run

    expect(result[:money_in_cents]).to eq(550_00)
    expect(result[:money_out_cents]).to eq(200_00)
    expect(link_value(result, "ACH transfers", "Hack Night")).to eq(50.0)
    expect(link_value(result, "Hack Night", "Rent")).to eq(200.0)
  end

  it "folds sources under 1% of income into Other income and lists what it folded" do
    add_item("Invoice", 1_000_00)
    add_item("Donation", 10_00)
    add_item("CheckDeposit", 5_00)

    result = run

    expect(node_names(result, "income")).to eq(["Invoices", "Other income"])
    expect(link_value(result, "Other income", "Hack Night")).to eq(15.0)
    expect(result[:nodes].find { |node| node[:name] == "Other income" }[:breakdown]).to eq([{ name: "Donations", value: 10.0 }, { name: "Check deposits", value: 5.0 }])
  end

  it "folds categories under 1% of spending into Other spending and lists what it folded" do
    add_item("Invoice", 1_000_00)
    add_item("CardCharge", -500_00, settled: "travel")
    add_item("CardCharge", -5_00, settled: "food-fun")
    add_item("CardCharge", -3_00, settled: "prizes")

    result = run

    expect(node_names(result, "expense")).to eq(["Travel", "Other spending"])
    expect(link_value(result, "Hack Night", "Other spending")).to eq(8.0)
    expect(result[:nodes].find { |node| node[:name] == "Other spending" }[:breakdown]).to eq([{ name: "Food / fun", value: 5.0 }, { name: "Prizes", value: 3.0 }])
  end

  describe "detailed" do
    before do
      add_item("Invoice", 10_000_00)
      add_item("CardCharge", -5_000_00, settled: "travel")
      add_item("CardCharge", -50_00, settled: "food-fun")
      add_item("CardCharge", -30_00, settled: "prizes")
      add_item("CardCharge", -2_00, settled: "rent")
      add_item("CardCharge", -1_00, settled: "venue")
    end

    it "breaks out categories the regular chart folds, folding only those under 0.1%" do
      result = described_class.new(event).run(detailed: true)

      expect(node_names(result, "expense")).to eq(["Travel", "Food / fun", "Prizes", "Other spending"])
      expect(result[:nodes].find { |node| node[:name] == "Other spending" }[:breakdown]).to eq([{ name: "Rent", value: 2.0 }, { name: "Venue", value: 1.0 }])
    end

    it "runs alongside the regular chart on one instance without mixing their breakdowns" do
      engine = described_class.new(event)

      regular = engine.run
      detailed = engine.run(detailed: true)

      expect(node_names(regular, "expense")).to eq(["Travel", "Other spending"])
      expect(regular[:nodes].find { |node| node[:name] == "Other spending" }[:breakdown].size).to eq(4)
      expect(detailed[:nodes].find { |node| node[:name] == "Other spending" }[:breakdown].size).to eq(2)
      expect(detailed.except(:nodes, :links)).to eq(regular.except(:nodes, :links))
    end
  end

  it "keeps a lone small source under its own name" do
    add_item("Invoice", 1_000_00)
    add_item("Donation", 10_00)

    result = run

    expect(node_names(result, "income")).to eq(["Invoices", "Donations"])
    expect(result[:nodes].find { |node| node[:name] == "Donations" }).not_to have_key(:breakdown)
  end

  it "always folds income without a linked object into Other income, without listing it" do
    add_item(nil, 500_00)
    add_item("Invoice", 100_00)

    result = run

    expect(node_names(result, "income")).to eq(["Invoices", "Other income"])
    expect(link_value(result, "Other income", "Hack Night")).to eq(500.0)
    expect(result[:nodes].find { |node| node[:name] == "Other income" }).not_to have_key(:breakdown)
  end

  it "labels Stripe fee reimbursements apart from Stripe fees" do
    add_item("FeeReimbursementGroup", 100_00)
    add_item("StripeServiceFee", -30_00, settled: "stripe-service-fees")

    result = run

    expect(link_value(result, "Stripe fee reimbursements", "Hack Night")).to eq(100.0)
    expect(link_value(result, "Hack Night", "Stripe service fees")).to eq(30.0)
  end

  describe "internal transfers" do
    def add_transfer(to:, amount_cents:)
      disbursement = create(:disbursement, source_event: event, event: to, amount: amount_cents)
      add_item("Disbursement::Outgoing", -amount_cents, settled: "internal-transfer").tap do |item|
        item.update_columns(linked_object_id: disbursement.id)
      end
    end

    it "breaks them down by the organization they went to" do
      robotics = create(:event, name: "Robotics Club")
      fund = create(:event, name: "Hackathon Fund")
      add_item("Invoice", 1_000_00)
      add_transfer(to: robotics, amount_cents: 200_00)
      add_transfer(to: robotics, amount_cents: 100_00)
      add_transfer(to: fund, amount_cents: 100_00)
      add_item("CardCharge", -50_00, settled: "travel")

      result = run

      expect(link_value(result, "Hack Night", "Internal transfer")).to eq(400.0)
      expect(node_names(result, "destination")).to eq(["Robotics Club", "Hackathon Fund"])
      expect(link_value(result, "Internal transfer", "Robotics Club")).to eq(300.0)
      expect(link_value(result, "Internal transfer", "Hackathon Fund")).to eq(100.0)
    end

    it "puts internal transfers that aren't to another organization under Other organizations" do
      add_item("Invoice", 1_000_00)
      add_transfer(to: create(:event, name: "Robotics Club"), amount_cents: 300_00)
      add_item("AchTransfer", -100_00, settled: "internal-transfer")

      result = run

      expect(node_names(result, "destination")).to eq(["Robotics Club", "Other organizations"])
      expect(link_value(result, "Internal transfer", "Other organizations")).to eq(100.0)
    end

    it "doesn't name destinations that aren't transparent" do
      add_item("Invoice", 1_000_00)
      add_transfer(to: create(:event, name: "Robotics Club"), amount_cents: 300_00)
      add_transfer(to: create(:event, name: "Secret Club", is_public: false), amount_cents: 200_00)
      add_transfer(to: create(:event, name: "Hidden Club", hidden_at: Time.current), amount_cents: 100_00)

      result = run

      expect(node_names(result, "destination")).to eq(["Robotics Club", "Other organizations"])
      expect(link_value(result, "Internal transfer", "Other organizations")).to eq(300.0)
      expect(result.to_s).not_to include("Secret Club", "Hidden Club")
    end

    it "doesn't list unnamed destinations in Other organizations' breakdown" do
      add_item("Invoice", 100_000_00)
      add_transfer(to: create(:event, name: "Robotics Club"), amount_cents: 50_000_00)
      add_transfer(to: create(:event, name: "Tiny Club"), amount_cents: 10_00)
      add_transfer(to: create(:event, name: "Secret Club", is_public: false), amount_cents: 20_00)

      result = run

      breakdown = result[:nodes].find { |node| node[:name] == "Other organizations" }[:breakdown]
      expect(breakdown.map { |entry| entry[:name] }).to eq(["Tiny Club", "Other"])
      expect(result.to_s).not_to include("Secret Club")
    end

    it "adds no further level without internal transfers" do
      add_item("Invoice", 1_000_00)
      add_item("CardCharge", -50_00, settled: "travel")

      expect(node_names(run, "destination")).to be_empty
    end
  end

  it "only includes transactions within the date range" do
    add_item("Invoice", 1_000_00, date: 2.years.ago.to_date)
    add_item("Donation", 300_00, date: 1.week.ago.to_date)

    result = run(start_date: 1.month.ago, end_date: Time.now)

    expect(result[:money_in_cents]).to eq(300_00)
    expect(node_names(result, "income")).to eq(["Donations"])
  end
end
