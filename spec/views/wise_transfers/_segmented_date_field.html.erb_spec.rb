# frozen_string_literal: true

require "rails_helper"

RSpec.describe "wise_transfers/_segmented_date_field" do
  # Each payout method's edit form and the Add method form render this field with the same input id,
  # and picking a date in one calendar used to fill in every copy
  it "pairs each copy of the field with its own calendar, even when their input ids match" do
    render inline: <<~ERB, locals: { details: build(:wise_transfer_payout_method_details) }
      <% 2.times do %>
        <%= form_with model: details, scope: :payout_method_wise_transfer, url: "/" do |form| %>
          <%= render "wise_transfers/segmented_date_field", form:, field: { key: "recipient_birthday" }, input_options: { id: "payout_method_wise_transfer_recipient_birthday_gbp" } %>
        <% end %>
      <% end %>
    ERB

    page = Nokogiri::HTML5(rendered)
    pairs = page.css("[data-controller='menu']").map do |field|
      [field.at_css("[data-segmented-data-input-picker-id-value]")["data-segmented-data-input-picker-id-value"],
       field.at_css("[data-controller='date-range-picker']")["data-picker-id"]]
    end

    expect(pairs.size).to eq(2)
    pairs.each { |boxes, calendar| expect(boxes).to eq(calendar) }
    expect(pairs.map(&:first).uniq.size).to eq(2)
  end

  it "names the boxes for screen readers and gives the label a box to point at" do
    render inline: <<~ERB, locals: { details: build(:wise_transfer_payout_method_details) }
      <%= form_with model: details, scope: :payout_method_details, url: "/" do |form| %>
        <%= render "wise_transfers/segmented_date_field", form:, field: { key: "recipient_birthday", label: "Recipient's date of birth" }, input_options: { id: "birthday" } %>
      <% end %>
    ERB

    page = Nokogiri::HTML5(rendered)
    expect(page.at_css("[role=group]")["aria-label"]).to eq("Recipient's date of birth")
    expect(page.css("input.segment").map { |box| box["aria-label"] }).to eq(%w[Month Day Year])
    expect(page.at_css("input.segment")["id"]).to eq("birthday_month")
  end
end
