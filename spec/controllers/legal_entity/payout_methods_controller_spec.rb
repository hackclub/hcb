# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity::PayoutMethodsController do
  include SessionSupport

  let(:user) { create(:user) }
  let(:legal_entity) { user.personal_legal_entity }

  def ach(account: "12345678")
    LegalEntity::PayoutMethod::AchTransfer.new(account_number: account, routing_number: "021000021")
  end

  before do
    create_session(user, verified: true)
  end

  describe "loading payout forms" do
    render_views

    it "renders the add frame for the selected legal entity" do
      get :new, params: { legal_entity_id: legal_entity.id }

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML5(response.body)
      expect(body.at_css("turbo-frame#new_payout_method_form form input[name='legal_entity_id']")["value"]).to eq(legal_entity.id.to_s)
    end

    it "renders only the requested edit form" do
      method = create(:legal_entity_payout_method, legal_entity:)

      get :edit, params: { id: method.id }

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML5(response.body)
      expect(body.at_css("turbo-frame form#payout_method_form_#{method.id} input[name='inline_payout_edit']")).to be_present
      expect(body.css("form").size).to eq(1)
    end

    it "does not serve an edit form for a method the user cannot access" do
      other = create(:legal_entity_payout_method)

      get :edit, params: { id: other.id }

      expect(response).to redirect_to(settings_payouts_path)
    end

    it "does not serve an add form for another user's legal entity" do
      other = create(:user).personal_legal_entity

      expect { get :new, params: { legal_entity_id: other.id } }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe "failed inline update" do
    render_views

    it "replaces only the submitted edit form and preserves its attempted values" do
      method = create(:legal_entity_payout_method, legal_entity:)

      patch :update, format: :turbo_stream, params: {
        id: method.id, inline_payout_edit: "1", user_id: user.id,
        user: { payout_method_name: "Tried nickname", payout_method_ach_transfer: { account_number: "invalid", routing_number: "" } }
      }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include(%(target="payout_method_form_#{method.id}"), %(id="payout_method_form_#{method.id}"),
                                       "Tried nickname", "Account number must be only numbers")
      expect(method.reload).not_to be_archived
    end
  end

  describe "failed HTML update" do
    render_views

    it "renders the original row open with attempted values instead of loading another form" do
      method = create(:legal_entity_payout_method, legal_entity:)
      other = create(:legal_entity_payout_method, legal_entity:)

      patch :update, params: {
        id: method.id,
        user: { payout_method_name: "Unsaved nickname", payout_method_ach_transfer: { account_number: "invalid", routing_number: "" } }
      }

      expect(response).to have_http_status(:unprocessable_content)
      body = Nokogiri::HTML5(response.body)
      form = body.at_css("form#payout_method_form_#{method.id}")
      expect(form.parent).not_to have_attribute("hidden")
      expect(form.at_css("input[name='user[payout_method_name]']")["value"]).to eq("Unsaved nickname")
      expect(body.at_css("form#payout_method_form_#{other.id}")).to be_nil
      expect(flash[:error]).to include("Account number must be only numbers")
    end
  end

  describe "#create" do
    render_views

    it "adds a payout method" do
      expect do
        post(:create, params: {
               user: {
                 payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
                 payout_method_ach_transfer: { account_number: "12345678", routing_number: "021000021" }
               }
             })
      end.to change { legal_entity.reload.payout_methods.count }.by(1)
    end

    it "stores the user-provided nickname" do
      post(:create, params: {
             user: {
               payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
               payout_method_name: "My Chase Bank Account",
               payout_method_ach_transfer: { account_number: "12345678", routing_number: "021000021" }
             }
           })

      expect(legal_entity.reload.payout_methods.last.name).to eq("My Chase Bank Account")
    end

    it "re-renders the add-method modal form in place on turbo stream submissions when details are invalid" do
      expect do
        post(:create, params: {
               user: {
                 payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
                 payout_method_ach_transfer: { account_number: "", routing_number: "" }
               }
             }, format: :turbo_stream)
      end.not_to(change { legal_entity.reload.payout_methods.count })

      expect(response).to have_http_status(422)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include("<turbo-stream")
      expect(response.body).to include('action="replace"')
      expect(response.body).to include('target="add_payout_method_form"')
      expect(response.body).to include('id="add_payout_method_form"')
      expect(response.body).to include('action="/my/settings/payouts/methods"')
      expect(response.body).to include("Routing number must be 9 digits")
      expect(response.body).to include("Account number must be only numbers")
    end

    it "responds with a turbo stream when the browser sends the Turbo form-submit Accept header" do
      @request.headers["Accept"] = "text/vnd.turbo-stream.html, text/html, application/xhtml+xml"

      post(:create, params: {
             user: {
               payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
               payout_method_ach_transfer: { account_number: "", routing_number: "" }
             }
           })

      expect(response).to have_http_status(422)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")
      expect(response.body).to include('target="add_payout_method_form"')
    end

    it "renders the full settings page for non-Turbo html submissions when details are invalid" do
      post(:create, params: {
             user: {
               payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
               payout_method_ach_transfer: { account_number: "", routing_number: "" }
             }
           }, format: :html)

      expect(response).to have_http_status(422)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("Routing number must be 9 digits and Account number must be only numbers")
      expect(response.body).to include('id="add_payout_method_modal"')
    end

    context "when an admin adds a payout method for another user" do
      let(:admin) { create(:user, :make_admin) }

      before { create_session(admin, verified: true) }

      it "adds the method to the target user's entity, not the admin's" do
        expect do
          post(:create, params: {
                 legal_entity_id: legal_entity.id,
                 user: {
                   payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
                   payout_method_ach_transfer: { account_number: "12345678", routing_number: "021000021" }
                 }
               })
        end.to change { legal_entity.reload.payout_methods.count }.by(1)

        expect(admin.personal_legal_entity.reload.payout_methods.count).to eq(0)
      end

      it "re-renders the target user's form on invalid turbo stream submissions" do
        post(:create, params: {
               legal_entity_id: legal_entity.id,
               user_id: user.id,
               user: {
                 payout_method_type: "LegalEntity::PayoutMethod::AchTransfer",
                 payout_method_ach_transfer: { account_number: "", routing_number: "" }
               }
             }, format: :turbo_stream)

        expect(response).to have_http_status(422)
        expect(response.media_type).to eq("text/vnd.turbo-stream.html")
        expect(response.body).to match(/name="user_id"[^>]*value="#{user.id}"/)
      end
    end
  end

  describe "#update" do
    it "creates a new record and archives the old one instead of mutating in place" do
      pm = legal_entity.payout_methods.create!(default: true, details: ach)

      patch(:update, params: {
              id: pm.id,
              user: { payout_method_ach_transfer: { account_number: "99999999", routing_number: "021000021" } }
            })

      # Old record is archived (not destroyed) and disappears from the active list.
      expect(pm.reload.archived).to be(true)
      expect(legal_entity.payout_methods.unarchived).not_to include(pm)

      new_pm = legal_entity.reload.default_payout_method
      expect(new_pm).not_to eq(pm)
      expect(new_pm.details.account_number).to eq("99999999")
    end

    it "updates only the nickname when ACH numbers come back masked, keeping the real values" do
      pm = legal_entity.payout_methods.create!(default: true, details: ach(account: "12345678"), name: "Old name")

      patch(:update, params: {
              id: pm.id,
              user: {
                payout_method_name: "My Chase Bank Account",
                payout_method_ach_transfer: { account_number: "••••5678", routing_number: "•••••0021" }
              }
            })

      new_pm = legal_entity.reload.default_payout_method
      expect(new_pm.name).to eq("My Chase Bank Account")
      expect(new_pm.details.account_number).to eq("12345678")
      expect(new_pm.details.routing_number).to eq("021000021")
    end

    it "blocks editing a method while a report using it is in-flight" do
      pm = legal_entity.payout_methods.create!(default: true, details: ach)
      create(:reimbursement_report, user:, event: create(:event), aasm_state: :submitted, legal_entity_payout_method: pm)

      patch(:update, params: {
              id: pm.id,
              user: { payout_method_ach_transfer: { account_number: "99999999", routing_number: "021000021" } }
            })

      expect(flash[:error]).to match(/being processed/i)
      expect(LegalEntity::PayoutMethod.exists?(pm.id)).to be(true)
      expect(pm.reload.details.account_number).to eq("12345678")
    end
  end

  describe "#archive" do
    it "blocks removing a method while a report using it is in-flight" do
      pm = legal_entity.payout_methods.create!(default: true, details: ach)
      create(:reimbursement_report, user:, event: create(:event), aasm_state: :reimbursement_requested, legal_entity_payout_method: pm)

      delete(:archive, params: { id: pm.id })

      expect(flash[:error]).to match(/being processed/i)
      expect(LegalEntity::PayoutMethod.exists?(pm.id)).to be(true)
    end

    it "does not allow removing the default method while other methods remain" do
      default_pm = legal_entity.payout_methods.create!(default: true, details: ach)
      legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))

      delete(:archive, params: { id: default_pm.id })

      expect(flash[:error]).to match(/default/i)
      expect(default_pm.reload.archived).to be(false)
      expect(default_pm).to be_default
    end

    it "removes the default method when it is the only unarchived method" do
      default_pm = legal_entity.payout_methods.create!(default: true, details: ach)

      delete(:archive, params: { id: default_pm.id })

      expect(flash[:success]).to match(/removed/i)
      expect(default_pm.reload.archived).to be(true)
      expect(default_pm).not_to be_default
    end

    it "unpins a draft report from the sole removed method" do
      default_pm = legal_entity.payout_methods.create!(default: true, details: ach)
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft, legal_entity_payout_method: default_pm)

      delete(:archive, params: { id: default_pm.id })

      expect(report.reload.legal_entity_payout_method).to be_nil
    end

    it "archives a removed method instead of destroying it" do
      legal_entity.payout_methods.create!(default: true, details: ach)
      other_pm = legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))

      delete(:archive, params: { id: other_pm.id })

      expect(LegalEntity::PayoutMethod.exists?(other_pm.id)).to be(true)
      expect(other_pm.reload.archived).to be(true)
      expect(legal_entity.payout_methods.unarchived).not_to include(other_pm)
    end

    it "reassigns a draft report to the default when its (non-default) method is removed" do
      default_pm = legal_entity.payout_methods.create!(default: true, details: ach)
      other_pm = legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))
      report = create(:reimbursement_report, user:, event: create(:event), aasm_state: :draft, legal_entity_payout_method: other_pm)

      delete(:archive, params: { id: other_pm.id })

      expect(report.reload.legal_entity_payout_method).to eq(default_pm)
    end

    it "can't act on an already-archived method" do
      legal_entity.payout_methods.create!(default: true, details: ach)
      archived = legal_entity.payout_methods.create!(default: false, archived: true, details: ach(account: "99999999"))

      delete(:archive, params: { id: archived.id })

      expect(flash[:error]).to match(/not found/i)
    end
  end

  describe "#set_default" do
    it "is allowed even when another method is locked by an in-flight report" do
      locked_pm = legal_entity.payout_methods.create!(default: true, details: ach)
      create(:reimbursement_report, user:, event: create(:event), aasm_state: :submitted, legal_entity_payout_method: locked_pm)
      other_pm = legal_entity.payout_methods.create!(default: false, details: ach(account: "99999999"))

      patch(:set_default, params: { id: other_pm.id })

      expect(other_pm.reload).to be_default
      expect(locked_pm.reload).not_to be_default
    end
  end
end
