# frozen_string_literal: true

require "rails_helper"

RSpec.describe "reimbursement/expenses/_form" do
  # a report renders one of these forms per expense, so Rails' default ids
  # repeated and every label pointed at the first expense's field
  it "points each expense's labels at its own fields" do
    allow(view).to receive(:allowed_to?).and_return(false)
    report = create(:reimbursement_report)
    expenses = [
      create(:reimbursement_expense, report:),
      create(:reimbursement_expense, report:, type: "Reimbursement::Expense::Mileage"),
    ]

    render inline: <<~ERB, locals: { expenses: }
      <% expenses.each do |expense| %>
        <%= render "reimbursement/expenses/form", expense: %>
      <% end %>
    ERB

    page = Nokogiri::HTML5(rendered)
    forms = page.css("form")
    expect(forms.size).to eq(2)

    forms.zip(expenses).each do |form, expense|
      labels = form.css("label[for]")
      expect(labels.map(&:text)).to contain_exactly("Memo", expense.value_label, "Category", "Description")
      labels.each do |label|
        field = page.css("[id='#{label["for"]}']")
        expect(field.size).to eq(1), "#{label.text} on expense #{expense.id} points at #{field.size} elements"
        expect(field.first.ancestors("form").first).to eq(form)
      end
    end

    expect(page.at_css("#reimbursement_expense_memo_#{expenses.first.id}")).to be_present
  end
end
