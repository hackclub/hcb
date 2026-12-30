# frozen_string_literal: true

require "rails_helper"

RSpec.describe DateSelectHelper, type: :helper do
  let(:user) { build(:user, birthday: Date.new(2008, 3, 9)) }

  def render_field
    html = +""
    helper.form_with(model: user, url: "/", namespace: "modal") do |form|
      html << helper.date_select_label(form, :birthday)
      html << helper.date_select_group(form, :birthday, { order: [:month, :day, :year] }, { required: true }, class: "flex")
    end
    Nokogiri::HTML5.fragment(html)
  end

  it "points the label at the month and names the group after it" do
    field = render_field
    label = field.at_css("label")

    expect(label["for"]).to eq("modal_user_birthday_2i")
    expect(field.at_css("select##{label["for"]}")).to be_present
    expect(field.at_css("div.flex[role=group]")["aria-labelledby"]).to eq(label["id"])
  end

  it "names each select and leaves what it submits alone" do
    selects = render_field.css("div[role=group] > select")

    expect(selects.pluck("aria-label")).to eq(%w[Month Day Year])
    expect(selects.pluck("name")).to eq(%w[user[birthday(2i)] user[birthday(3i)] user[birthday(1i)]])
    expect(selects.map { |select| select.at_css("option[selected]")["value"] }).to eq(%w[3 9 2008])
    expect(selects.pluck("required")).to all(be_present)
  end
end
