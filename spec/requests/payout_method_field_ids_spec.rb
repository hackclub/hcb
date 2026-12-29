# frozen_string_literal: true

require "rails_helper"

# Every payout method's edit form sits in the page next to the Add method form. Without their own ids, labels in one
# pointed at fields in another.
RSpec.describe "Payout method field ids", type: :request do
  let(:user) { create(:user) }

  before do
    user.personal_legal_entity.payout_methods.create!(default: true, details: create(:check_payout_method_details))
    user.personal_legal_entity.payout_methods.create!(details: create(:wise_transfer_payout_method_details))

    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)

    get settings_payouts_path
  end

  let(:doc) { Nokogiri::HTML5(response.body) }

  # Like a browser resolving a label's `for`: the first element on the page with that id
  def element_with_id(id)
    doc.at_xpath("//*[@id=$id]", nil, id:)
  end

  # Compared as a boolean: a failing `eq` on a node would make RSpec inspect a form with thousands of children
  def in_form?(node, form)
    node.ancestors.find { it.name == "form" } == form
  end

  it "doesn't repeat ids" do
    ids = doc.css(".payout-methods [id]").map { it["id"] }
    expect(ids.tally.select { _2 > 1 }.keys).to be_empty
  end

  it "points each payout form's labels at fields in that form" do
    # The Add method form has no id of its own; #add_payout_method_form is the div around it
    forms = doc.css("form[id^='payout_method_form_'], #add_payout_method_form form")
    expect(forms.size).to eq(3)

    forms.each do |form|
      form.css("label[for]").each do |label|
        # A label whose target is missing from the page is a separate bug, not one this checks for
        target = element_with_id(label["for"])
        next unless target

        expect(in_form?(target, form)).to be(true), "#{label['for']} isn't in its label's form"
      end
    end
  end

  it "points the Wise date of birth label at the month box in the same form" do
    labels = doc.css("form[id^='payout_method_form_'] label").select { it.text.include?("Recipient's date of birth") }
    expect(labels).not_to be_empty

    labels.each do |label|
      month = element_with_id(label["for"])
      expect(month&.[]("data-segmented-data-input-target")).to eq("month")
      expect(in_form?(month, label.ancestors.find { it.name == "form" })).to be(true)
    end
  end
end
