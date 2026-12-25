# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin employee and W9 search", type: :request do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Fiona Hackworth") }
  let_it_be(:ada) { create(:user, full_name: "Ada Lovelace", email: "ada@example.com") }
  let_it_be(:grace) { create(:user, full_name: "Grace Hopper", email: "grace@example.com") }
  let_it_be(:robotics) { create(:event, name: "Robotics Club") }
  let_it_be(:chess) { create(:event, name: "Chess Society") }

  before do
    session = create(:user_session, user: admin, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def rows(path, q)
    get path, params: { q: }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css("tbody > tr").map { |row| row.text.squish }
  end

  shared_examples "a search box" do
    it "treats special characters as text, not as part of the query" do
      ["' OR 1=1 --", "%", "_", "\\", "nobody | ada"].each do |q|
        expect(rows(path, q)).to be_empty, "#{q.inspect} matched"
      end
    end

    it "shows everything for a blank search" do
      expect(rows(path, "").size).to eq(2)
    end
  end

  describe "employees" do
    let(:path) { "/admin/employees" }

    before do
      Employee.create!(event: robotics, entity: ada)
      Employee.create!(event: chess, entity: grace)
    end

    it "matches a name, an email or an organization" do
      expect(rows(path, "lovel")).to contain_exactly(a_string_including("Ada Lovelace"))
      expect(rows(path, "grace@example.com")).to contain_exactly(a_string_including("Grace Hopper"))
      expect(rows(path, "robotics")).to contain_exactly(a_string_including("Ada Lovelace"))
    end

    it_behaves_like "a search box"
  end

  describe "employee payments" do
    let(:path) { "/admin/employee_payments" }

    before do
      [[robotics, ada, "Workshop hours"], [chess, grace, "Travel"]].each do |event, user, title|
        payment = Employee.create!(event:, entity: user).payments.create!(title:, amount_cents: 50_00)
        Receipt.create!(receiptable: payment, user:, file: fixture_file_upload("receipt.png", "image/png"))
      end
    end

    it "matches a title, an employee or an organization" do
      expect(rows(path, "workshop")).to contain_exactly(a_string_including("Workshop hours"))
      expect(rows(path, "hopper")).to contain_exactly(a_string_including("Travel"))
      expect(rows(path, "chess")).to contain_exactly(a_string_including("Travel"))
    end

    it_behaves_like "a search box"
  end

  describe "W9s" do
    let(:path) { "/admin/w9s" }

    before do
      [ada, grace].each { |user| user.w9s.create!(url: "https://example.com/#{user.id}", signed_at: Time.current, uploaded_by: admin) }
    end

    it "matches whose W9 it is, not who uploaded it" do
      expect(rows(path, "ada@example.com")).to contain_exactly(a_string_including("Ada Lovelace"))
      expect(rows(path, "hackworth")).to be_empty
    end

    it_behaves_like "a search box"
  end
end
