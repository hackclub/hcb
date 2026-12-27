# frozen_string_literal: true

require "rails_helper"

# The pickers where someone chooses one of their own organizations ship every
# choice to the browser in the page. These pin down exactly which organizations
# each one offers, so nobody is shown one they aren't on, or can't use there.
RSpec.describe "event pickers" do
  include SessionSupport

  let_it_be(:user) { create(:user) }

  def join(event, role: :member)
    create(:organizer_position, user:, event:, role:)
    event
  end

  def page_doc
    Nokogiri::HTML5(response.body)
  end

  def picker_for(field_name, doc: page_doc)
    hidden = doc.at_css("input[type=hidden][name='#{field_name}'][data-combobox-target=hidden]")
    expect(hidden).to be_present, "no combobox submits #{field_name}"
    hidden.ancestors(".combobox").first
  end

  def choice_labels(picker)
    JSON.parse(picker["data-combobox-choices-value"]).pluck("label")
  end

  shared_examples "a picker that searches only the page" do
    it "doesn't fetch choices from anywhere, and has no <select> of organizations" do
      expect(picker["data-combobox-url-value"]).to be_nil
      expect(page_doc.at_css("select[name='#{field_name}']")).to be_nil
    end

    it "labels the picker" do
      input = picker.at_css("input[role=combobox]")
      expect(page_doc.at_css("label[for='#{input['id']}']")).to be_present
    end
  end

  describe MyController, type: :controller do
    render_views

    describe "ordering a card" do
      let(:field_name) { "stripe_card[event_id]" }
      let(:picker) { picker_for(field_name) }

      # The organizations once for the group; each example gets its own page.
      before_all do
        join(create(:event, name: "Managed Org"), role: :manager)
        join(create(:event, name: "Member Org"))
        join(create(:event, name: "Read-only Org"), role: :reader)
        join(create(:event, :demo_mode, name: "Demo Org"))
        create(:organizer_position_invite, user:, event: create(:event, name: "Invited Org"))
        create(:event, name: "Stranger Org")
      end

      before do
        create_session(user, verified: true)
        get :cards
      end

      it_behaves_like "a picker that searches only the page"

      it "offers only the organizations the user can issue a card on" do
        expect(choice_labels(picker)).to eq(["Managed Org", "Member Org"])
      end

      it "never puts an organization the user isn't on in the page" do
        expect(response.body).not_to include("Stranger Org")
      end

      it "doesn't preselect one of several" do
        expect(picker["data-combobox-selected-value"]).to be_blank
      end
    end

    it "preselects the only organization a user can order a card on" do
      event = join(create(:event, name: "Only Org"))
      create_session(user, verified: true)

      get :cards

      expect(picker_for("stripe_card[event_id]")["data-combobox-selected-value"]).to eq(event.id.to_s)
    end

    it "doesn't offer an admin organizations they aren't on" do
      admin = create(:user, :make_admin)
      create(:organizer_position, user: admin, event: create(:event, name: "Admin's Org"))
      create(:event, name: "Stranger Org")
      create_session(admin, verified: true)

      get :cards

      expect(choice_labels(picker_for("stripe_card[event_id]"))).to eq(["Admin's Org"])
      expect(response.body).not_to include("Stranger Org")
    end

    describe "starting a reimbursement report" do
      let(:field_name) { "reimbursement_report[event_id]" }
      let(:picker) { picker_for(field_name) }

      before_all do
        join(create(:event, name: "Managed Org"), role: :manager)
        join(create(:event, name: "Member Org"))
        join(create(:event, name: "Read-only Org"), role: :reader)
        join(create(:event, :demo_mode, name: "Demo Org"))

        filed_with = create(:event, name: "Public Page Org", public_reimbursement_page_enabled: true)
        create(:reimbursement_report, user:, event: filed_with)
        create(:event, name: "Unvisited Public Page Org", public_reimbursement_page_enabled: true)
        create(:reimbursement_report, user:, event: create(:event, name: "Private Org Filed With"))
        create(:event, name: "Stranger Org")
      end

      before do
        create_session(user, verified: true)
        get :reimbursements
      end

      it_behaves_like "a picker that searches only the page"

      it "offers the user's organizations and public pages they've filed with" do
        expect(choice_labels(picker)).to eq(["Managed Org", "Member Org", "Public Page Org", "Read-only Org"])
      end

      it "never puts an organization the user has no tie to in the page" do
        expect(response.body).not_to include("Unvisited Public Page Org")
        expect(response.body).not_to include("Stranger Org")
      end
    end
  end

  describe Reimbursement::ReportsController, type: :controller do
    render_views

    describe "moving an expense to a new report" do
      let_it_be(:report) { create(:reimbursement_report, user:, event: join(create(:event, name: "Report Org"))) }
      let_it_be(:expenses) { create_list(:reimbursement_expense, 2, report:) }

      before_all do
        join(create(:event, name: "Member Org"))
        join(create(:event, name: "Hidden Org", hidden_at: 1.day.ago))
        join(create(:event, :demo_mode, name: "Demo Org"))
        create(:event, name: "Stranger Org")
      end

      before do
        create_session(user, verified: true)
        get :show, params: { id: report.hashid }
      end

      def pickers
        page_doc.css("input[type=hidden][name='reimbursement_expense[event_id]'][data-combobox-target=hidden]")
                .map { |hidden| hidden.ancestors(".combobox").first }
      end

      it "offers only the user's visible, non-demo organizations" do
        expect(pickers.map { |p| choice_labels(p) }).to all(eq(["Member Org", "Report Org"]))
      end

      it "never puts an organization the user isn't on in the page" do
        expect(response.body).not_to include("Stranger Org")
      end

      it "gives each expense's picker its own id and label" do
        ids = pickers.map { |p| p.at_css("input[role=combobox]")["id"] }

        expect(ids).to contain_exactly(*expenses.map { |e| "expense_#{e.id}_event_id" })
        ids.each do |id|
          expect(page_doc.css("##{id}").size).to eq(1)
          expect(page_doc.at_css("label[for='#{id}']")).to be_present
        end
      end
    end
  end

  describe DiscordController, type: :controller do
    render_views

    let(:field_name) { "event_id" }
    let(:picker) { picker_for(field_name) }

    before_all do
      join(create(:event, name: "Managed Org"), role: :manager)
      join(create(:event, name: "Member Org"))
      create(:event, name: "Stranger Org")
    end

    before do
      guild = instance_double(Discordrb::Server, id: 1, name: "Test Guild", icon_url: nil)
      channel = instance_double(Discordrb::Channel, id: 2, name: "general")
      bot = instance_double(Discordrb::Bot, server: guild, channel:)
      allow(Discord::Bot).to receive(:bot).and_return(bot)

      create_session(user, verified: true)
      get :setup, params: {
        signed_guild_id: Discord.generate_signed("1", purpose: :link_server),
        signed_channel_id: Discord.generate_signed("2", purpose: :link_server)
      }
    end

    it_behaves_like "a picker that searches only the page"

    it "offers only the user's organizations" do
      expect(response).to have_http_status(:ok)
      expect(choice_labels(picker)).to eq(["Managed Org", "Member Org"])
      expect(response.body).not_to include("Stranger Org")
    end
  end
end
