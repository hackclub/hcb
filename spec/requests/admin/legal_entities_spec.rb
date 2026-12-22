# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::LegalEntities", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:signed_in_user) { admin }

  let(:recipient) { create(:user) }
  let(:personal) { recipient.personal_legal_entity }
  let(:corporation) { create(:legal_entity, :business, entity_type: :corporation, name: "Acme Inc.", users: [recipient]) }
  let(:event) { create(:event) }
  let(:managed) { create(:legal_entity, :person, managing_event: event, name: "Orpheus") }
  let!(:payee) { create(:payee, event:, legal_entity: managed, email: recipient.email, display_name: "Orpheus") }
  let!(:payout_method) do
    managed.payout_methods.create!(
      details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "87654321", routing_number: "021000021"),
      default: true
    )
  end

  before do
    session = create(:user_session, user: signed_in_user, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)

    managed.link_tax_legal_entity!(personal)
  end

  def sent_payment
    @sent_payment ||= create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
  end

  describe "POST /admin/legal_entities/:id/relink" do
    it "archives the managed entity and replaces it with one linked to the right entity" do
      sent = sent_payment
      pending = create(:payment, payee:)
      allow_any_instance_of(Payment).to receive(:create_payment_attempt!)

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      replacement = corporation.linked_managed_legal_entities.sole

      expect(response).to redirect_to(legal_entity_path(replacement))
      expect(managed.reload).to be_archived
      expect(managed.tax_legal_entity).to eq(personal)
      expect(managed.replaced_by).to eq(replacement)
      expect(payee.reload).to be_archived
      expect(replacement).to have_attributes(name: "Orpheus", managing_event: event, entity_type: "corporation", archived_at: nil)
      expect(replacement.payees.sole).to have_attributes(email: recipient.email, display_name: "Orpheus", archived_at: nil)
      expect(payout_method.reload.legal_entity).to eq(replacement)
      expect(pending.reload.legal_entity).to eq(replacement)
      expect(pending.requires_tax_form).to be(false)
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "leaves the old entity reported under its old link" do
      personal.update!(tin_hash: nil)
      corporation.update!(tin_hash: "acme-tin")
      sent = sent_payment

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(managed.reload.tin_hash).to be_nil
      expect(personal.tax_identification_number.payments).to include(sent)
      expect(corporation.tax_identification_number.payments).not_to include(sent)
    end

    it "refuses an entity that isn't the recipient's" do
      stranger = create(:user).personal_legal_entity

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: stranger.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(flash[:error]).to include("recipient's active legal entities")
      expect(managed.reload).not_to be_archived
    end

    it "refuses an archived managed entity" do
      managed.archive!

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(flash[:error]).to include("Only an active managed legal entity")
      expect(corporation.linked_managed_legal_entities).to be_empty
    end

    context "as an auditor" do
      let(:signed_in_user) { create(:user, :make_auditor) }

      it "isn't allowed" do
        post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

        expect(response).to redirect_to(root_path)
        expect(managed.reload).not_to be_archived
      end
    end
  end

  describe "linking an imported managed entity" do
    let(:imported) { create(:legal_entity, managing_event: event, name: "Acme LLC") }
    let!(:imported_payee) { create(:payee, event:, legal_entity: imported, email: recipient.email, display_name: "Acme LLC", imported_at: Time.current) }

    before { corporation }

    describe "GET /admin/legal_entities?needs_tax_link=1" do
      it "keeps a recipient with one unbanned legal entity" do
        personal.update!(banned_reason: "fraud")

        expect(LegalEntity.needs_tax_link).to contain_exactly(imported)
      end

      it "leaves out a recipient with no HCB account, and one whose legal entities are all banned" do
        imported_payee.update!(email: "nobody-yet@example.com")
        expect(LegalEntity.needs_tax_link).to be_empty

        imported_payee.update!(email: recipient.email)
        [personal, corporation].each { |le| le.update!(banned_reason: "fraud") }
        expect(LegalEntity.needs_tax_link).to be_empty
      end

      # An account the import created has only that, and nothing for an admin
      # to check the link against. The recipient chooses when they're paid.
      it "leaves out a recipient whose only candidate is a personal legal entity with no name" do
        corporation.archive!
        personal.update_columns(name: " ")

        expect(LegalEntity.needs_tax_link).to be_empty
      end

      it "keeps a recipient with a nameless personal legal entity and a business" do
        personal.update_columns(name: nil)

        expect(LegalEntity.needs_tax_link).to contain_exactly(imported)
      end

      it "leaves out a recipient whose only confirmable candidate is banned" do
        personal.update_columns(name: nil)
        corporation.update!(banned_reason: "fraud")

        expect(LegalEntity.needs_tax_link).to be_empty
      end

      it "leaves out a managed entity that's banned itself, since it can't be linked" do
        imported.update!(banned_reason: "fraud")

        expect(LegalEntity.needs_tax_link).to be_empty
      end

      it "leaves out managed entities that weren't imported, and archived ones" do
        manual = create(:legal_entity, managing_event: create(:event), name: "Typed in by hand")
        create(:payee, event: manual.managing_event, legal_entity: manual, email: recipient.email)

        expect(LegalEntity.needs_tax_link).to contain_exactly(imported)

        imported.archive!
        expect(LegalEntity.needs_tax_link).to be_empty
      end

      # A class method called on a relation runs inside that relation's scope,
      # which the ban lookups must not inherit.
      it "checks bans the same way whatever else the page is filtered by" do
        [personal, corporation].each { |le| le.update!(banned_reason: "fraud") }

        expect(LegalEntity.managed.needs_tax_link).to be_empty
        expect(LegalEntity.where(entity_type: imported.entity_type).needs_tax_link).to be_empty

        [{ managed: "1" }, { q: "Acme" }, { entity_type: imported.entity_type }].each do |filter|
          get admin_legal_entities_path(needs_tax_link: "1", **filter)

          expect(response).to have_http_status(:ok)
          expect(response.body).not_to include(legal_entity_path(imported))
        end
      end

      it "still narrows by the page's other filters" do
        get admin_legal_entities_path(needs_tax_link: "1", managed: "1", q: "Acme")
        expect(response.body).to include(legal_entity_path(imported))

        get admin_legal_entities_path(needs_tax_link: "1", q: "no such entity")
        expect(response.body).not_to include(legal_entity_path(imported))
      end

      it "offers the same filter and link forms in the redesigned admin layout" do
        Flipper.enable(Admin::SidebarLayout::FLAG, admin)

        get admin_legal_entities_path(needs_tax_link: "1")

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("main.admin-app")).to be_present
        expect(page.at_css("input[type=checkbox][name=needs_tax_link][checked]")).to be_present
        expect(page.css("form[action='#{link_tax_legal_entity_admin_legal_entity_path(imported.hashid)}']").size).to eq(2)
        expect(page.at_css("a[href='mailto:#{recipient.email}']")).to be_present
      ensure
        Flipper.disable(Admin::SidebarLayout::FLAG)
      end

      it "asks before linking, since a link can't be changed" do
        get admin_legal_entities_path(needs_tax_link: "1")

        forms = Nokogiri::HTML(response.body).css("form[action='#{link_tax_legal_entity_admin_legal_entity_path(imported.hashid)}']")
        expect(forms.size).to eq(2)
        expect(forms.map { |form| form["data-turbo-confirm"] }).to all(include("can't be undone"))
      end

      it "keeps the forms off the unfiltered list, in either layout" do
        get admin_legal_entities_path(q: imported.name)
        expect(response.body).to include(legal_entity_path(imported))
        expect(response.body).not_to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))

        Flipper.enable(Admin::SidebarLayout::FLAG, admin)
        get admin_legal_entities_path(q: imported.name)
        expect(response.body).to include(legal_entity_path(imported))
        expect(response.body).not_to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))
      end

      context "as an auditor" do
        let(:signed_in_user) { create(:user, :make_auditor) }

        it "lists them without the forms" do
          get admin_legal_entities_path(needs_tax_link: "1")

          expect(response).to have_http_status(:ok)
          expect(response.body).to include(legal_entity_path(imported))
          expect(response.body).not_to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))
        end

        it "lists them without the forms in the redesigned admin layout too" do
          Flipper.enable(Admin::SidebarLayout::FLAG, signed_in_user)

          get admin_legal_entities_path(needs_tax_link: "1")

          expect(Nokogiri::HTML(response.body).at_css("main.admin-app")).to be_present
          expect(response.body).to include(legal_entity_path(imported))
          expect(response.body).not_to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))
        end
      end

      it "lists imported managed entities that aren't linked, with the recipient's entities to choose from" do
        get admin_legal_entities_path(needs_tax_link: "1")

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))
        expect(response.body).to include("Acme Inc. (Corporation, no tax form)")
        expect(response.body).to include("Create business and link")
        # The linked, hand-made managed entity isn't in the queue.
        expect(response.body).not_to include(legal_entity_path(managed))
      end
    end

    describe "POST /admin/legal_entities/:id/link_tax_legal_entity" do
      it "links it and goes back to the queue" do
        queue = admin_legal_entities_path(needs_tax_link: "1")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: corporation.hashid }, headers: { "HTTP_REFERER" => queue }

        expect(response).to redirect_to(queue)
        expect(imported.reload).to have_attributes(tax_legal_entity: corporation, entity_type: "corporation")
        expect(LegalEntity.needs_tax_link).to be_empty
      end

      it "refuses an entity that isn't the recipient's" do
        stranger = create(:user).personal_legal_entity

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: stranger.hashid }

        expect(flash[:error]).to include("recipient's active legal entities")
        expect(imported.reload.tax_legal_entity).to be_nil
      end

      it "refuses a banned entity" do
        corporation.update!(banned_reason: "fraud")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: corporation.hashid }

        expect(flash[:error]).to include("banned")
        expect(imported.reload.tax_legal_entity).to be_nil
      end

      it "refuses a managed entity that's banned itself" do
        imported.update!(banned_reason: "fraud")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: corporation.hashid }

        expect(flash[:error]).to eq("This managed legal entity is banned.")
        expect(imported.reload.tax_legal_entity).to be_nil
      end

      it "shows the replacement when linking has to replace the entity" do
        create(:payment, payee: imported_payee).update_columns(aasm_state: "sent", sent_at: Time.current)

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: corporation.hashid }, headers: { "HTTP_REFERER" => legal_entity_url(imported) }

        replacement = corporation.linked_managed_legal_entities.sole
        expect(replacement).not_to eq(imported)
        expect(imported.reload).to be_archived
        expect(response).to redirect_to(legal_entity_path(replacement))
        expect(flash[:success]).to include("archived and replaced")
      end

      it "doesn't create a business for a recipient with no HCB account" do
        imported_payee.update!(email: "nobody-yet@example.com")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: "Hopper Consulting LLC", entity_type: "business" }

        expect(flash[:error]).to eq("The recipient doesn't have an HCB account.")
        expect(LegalEntity.where(name: "Hopper Consulting LLC")).to be_empty
      end

      it "refuses an entity that's already linked" do
        post link_tax_legal_entity_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

        expect(flash[:error]).to include("isn't linked yet")
        expect(managed.reload.tax_legal_entity).to eq(personal)
      end

      it "creates a business for the recipient and links to it" do
        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: " Hopper  Consulting LLC ", entity_type: "business" }

        business = recipient.legal_entities.find_by!(name: "Hopper Consulting LLC")
        expect(business).to have_attributes(entity_type: "business", managing_event: nil)
        expect(imported.reload).to have_attributes(tax_legal_entity: business, entity_type: "business")
      end

      it "doesn't create a business for a recipient whose legal entities are all banned" do
        [personal, corporation].each { |le| le.update!(banned_reason: "fraud") }

        expect(LegalEntity.needs_tax_link).to be_empty

        get legal_entity_path(imported.hashid)
        expect(response.body).not_to include("Create business and link")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: "Hopper Consulting LLC", entity_type: "business" }

        expect(flash[:error]).to eq("The recipient is banned.")
        expect(LegalEntity.where(name: "Hopper Consulting LLC")).to be_empty
      end

      it "doesn't create a business without a name or type, or when the link is refused" do
        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: "", entity_type: "business" }
        expect(flash[:error]).to include("legal name")

        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: "Hopper Consulting LLC", entity_type: "person" }
        expect(flash[:error]).to include("business type")

        allow_any_instance_of(LegalEntity).to receive(:link_tax_legal_entity!) do |le|
          le.errors.add(:base, "nope")
          raise ActiveRecord::RecordInvalid, le
        end
        post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { new_tax_legal_entity: "1", name: "Hopper Consulting LLC", entity_type: "business" }
        expect(flash[:error]).to eq("nope")

        expect(LegalEntity.where(name: "Hopper Consulting LLC")).to be_empty
        expect(imported.reload.tax_legal_entity).to be_nil
      end

      context "as an auditor" do
        let(:signed_in_user) { create(:user, :make_auditor) }

        it "isn't allowed" do
          post link_tax_legal_entity_admin_legal_entity_path(imported.hashid), params: { tax_legal_entity_id: corporation.hashid }

          expect(response).to redirect_to(root_path)
          expect(imported.reload.tax_legal_entity).to be_nil
        end
      end
    end

    it "offers to link it from the legal entity page" do
      get legal_entity_path(imported.hashid)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(link_tax_legal_entity_admin_legal_entity_path(imported.hashid))
    end
  end

  describe "POST /admin/legal_entities/:id/move_payment" do
    let(:sent) { sent_payment }

    before do
      sent
      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }
    end

    let(:replacement) { corporation.linked_managed_legal_entities.sole }

    it "moves a sent payment onto the managed entity that replaced it" do
      expect(sent.requires_tax_form).to be(true)

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: replacement.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(sent.reload.payee).to eq(replacement.payees.sole)
      expect(sent).to be_sent
      expect(sent.requires_tax_form).to be(false)
    end

    it "refuses any destination but the entity that replaced it" do
      sibling = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: sibling, email: recipient.email)

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: sibling.hashid }

      expect(flash[:error]).to be_present
      expect(sent.reload.legal_entity).to eq(managed)
    end

  end

  describe "admin tools on the legal entity page" do
    it "offers to relink a linked managed entity" do
      corporation

      get legal_entity_path(managed.hashid)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Relink")
      expect(response.body).to include("Acme Inc.")
    end

    it "offers to move the sent payments of a replaced managed entity" do
      sent_payment
      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      get legal_entity_path(managed.hashid)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(sent_payment.purpose)
      expect(response.body).to include("Move")
    end
  end
end
