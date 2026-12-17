# frozen_string_literal: true

require "rails_helper"

RSpec.describe "admin/_table_footer" do
  let(:users) { User.order(:id).page(1).per(2) }

  before do
    create_list(:user, 3)
    # The pager links back to the current page, so give it one.
    controller.request.path_parameters.merge!(controller: "admin", action: "users")
  end

  def footer
    Nokogiri::HTML.fragment(rendered).at_css("div.table-footer")
  end

  it "shows the page position, named by entry_name, and the pager" do
    render partial: "admin/table_footer", locals: { collection: users, entry_name: "people" }

    expect(footer.at_css("> div.flex-grow").text.squish).to eq("Displaying people 1 - 2 of 3 in total")
    expect(footer.at_css("> nav a[rel=next]")["href"]).to eq("/admin/users?page=2")
  end

  it "names the entries after the model without entry_name" do
    render partial: "admin/table_footer", locals: { collection: users }

    expect(footer.at_css(".flex-grow").text.squish).to eq("Displaying users 1 - 2 of 3 in total")
  end

  it "puts the block right after the page position" do
    render layout: "admin/table_footer", locals: { collection: users, entry_name: "people" } do
      ". <a href=\"/new\">Add one</a>".html_safe
    end

    expect(footer.at_css(".flex-grow").text.squish).to eq("Displaying people 1 - 2 of 3 in total. Add one")
    expect(footer.at_css(".flex-grow a[href='/new']")).to be_present
    expect(footer.at_css("nav a[rel=next]")).to be_present
  end

  it "shows only the block, without a pager, for an unpaginated table" do
    render layout: "admin/table_footer", locals: { collection: nil } do
      "3 users"
    end

    expect(footer.at_css(".flex-grow").text.squish).to eq("3 users")
    expect(footer.at_css("nav")).to be_nil
  end

  it "requires the collection" do
    expect { render partial: "admin/table_footer", locals: {} }.to raise_error(ActionView::Template::Error, /collection/)
  end
end
