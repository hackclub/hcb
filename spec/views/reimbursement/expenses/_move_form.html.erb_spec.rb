# frozen_string_literal: true

require "rails_helper"

RSpec.describe "reimbursement/expenses/_move_form" do
  # a report renders one of these forms per expense, so Rails' default id
  # repeated and every report label pointed at the first expense's select
  it "points each expense's labels at its own fields" do
    allow(view).to receive_messages(allowed_to?: true, current_user: create(:user, :make_admin))
    expenses = create_list(:reimbursement_expense, 2, report: create(:reimbursement_report))

    render inline: <<~ERB, locals: { expenses: }
      <% expenses.each do |expense| %>
        <div class="move"><%= render "reimbursement/expenses/move_form", expense: %></div>
      <% end %>
    ERB

    page = Nokogiri::HTML5(rendered)
    modals = page.css(".move")
    expect(modals.size).to eq(2)

    modals.each do |modal|
      labels = modal.css("label[for]")
      expect(labels.map(&:text)).to contain_exactly("Move to a pre-existing report", "Create a new report", "Move to any draft report")
      labels.each do |label|
        field = page.css("[id='#{label["for"]}']")
        expect(field.size).to eq(1), "#{label.text} points at #{field.size} elements"
        expect(field.first.ancestors(".move").first).to eq(modal)
      end
    end
  end
end
