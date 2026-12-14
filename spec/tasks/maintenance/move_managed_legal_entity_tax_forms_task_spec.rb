# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::MoveManagedLegalEntityTaxFormsTask do
  let(:recipient) { create(:user) }
  let(:personal) { recipient.personal_legal_entity.tap { |le| le.update!(tin_hash: "abc") } }
  let(:event) { create(:event) }
  let(:managed) { create(:legal_entity, :person, managing_event: event, tin_hash: "abc") }
  let!(:payee) { create(:payee, event:, legal_entity: managed, email: recipient.email) }

  before do
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
    allow(Tax::FormMailer).to receive(:with).and_return(double.as_null_object)
  end

  # Forms on a managed entity predate the validation that keeps them off one.
  def form_on(legal_entity, *traits, **attributes)
    build(:tax_form, *traits, legal_entity:, **attributes).tap { |form| form.save!(validate: false) }
  end

  def process
    described_class.process(managed)
    managed.reload
  end

  def sent_payment
    create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
  end

  it "moves the recipient's form to their entity with the same TIN and links the managed entity to it" do
    personal
    form = form_on(managed, :completed, tin_hash: "abc")

    process

    expect(form.reload.legal_entity).to eq(personal)
    expect(managed.tax_legal_entity).to eq(personal)
    expect(managed.latest_completed_tax_form).to eq(form)
  end

  context "when the managed entity has no TIN and a different type" do
    let(:managed) { create(:legal_entity, :business, managing_event: event) }

    it "takes the type of the entity it's linked to" do
      personal
      form = form_on(managed, :completed, tin_hash: "abc", entity_type: :person)

      process

      expect(form.reload.legal_entity).to eq(personal)
      expect(managed.tax_legal_entity).to eq(personal)
      expect(managed.entity_type).to eq("person")
    end

    it "replaces an active managed entity with sent payments whose type would change" do
      sent = sent_payment
      requires_tax_form = sent.requires_tax_form
      pending = create(:payment, payee:)
      personal
      form = form_on(managed, :completed, tin_hash: "abc", entity_type: :person)

      process

      replacement = personal.linked_managed_legal_entities.sole
      expect(form.reload.legal_entity).to eq(personal)
      expect(managed).to be_archived
      expect(managed).to have_attributes(entity_type: "business", tax_legal_entity: nil)
      expect(replacement).to have_attributes(entity_type: "person", managing_event: event, archived_at: nil)
      expect(sent.reload.legal_entity).to eq(managed)
      expect(sent.requires_tax_form).to eq(requires_tax_form)
      expect(pending.reload.legal_entity).to eq(replacement)
    end
  end

  it "gives the recipient's personal entity the form's TIN when it has none yet" do
    form = form_on(managed, :completed, tin_hash: "abc")

    process

    personal = recipient.personal_legal_entity.reload
    expect(personal.tin_hash).to eq("abc")
    expect(form.reload.legal_entity).to eq(personal)
    expect(managed.tax_legal_entity).to eq(personal)
  end

  context "when the managed entity is a business" do
    let(:managed) { create(:legal_entity, :business, name: "Acme", managing_event: event, tin_hash: "xyz") }

    it "creates the recipient a business entity with the form's TIN when they have none" do
      personal
      form = form_on(managed, :completed, tin_hash: "xyz", entity_type: :business)

      expect { process }.to change { recipient.legal_entities.count }.by(1)

      created = form.reload.legal_entity
      expect(created).to have_attributes(name: "Acme", entity_type: "business", tin_hash: "xyz", managing_event_id: nil)
      expect(created.users).to contain_exactly(recipient)
      expect(managed.tax_legal_entity).to eq(created)
    end

    it "puts every form with that TIN on the one entity it creates" do
      older = form_on(managed, :completed, tin_hash: "xyz", entity_type: :business, completed_at: 2.days.ago)
      newer = form_on(managed, :completed, tin_hash: "xyz", entity_type: :business, completed_at: 1.day.ago)

      expect { process }.to change { recipient.legal_entities.count }.by(1)

      expect(older.reload.legal_entity).to eq(newer.reload.legal_entity)
      expect(managed.tax_legal_entity).to eq(newer.legal_entity)
    end
  end

  it "leaves everything as it is when a completed form the organization entered stays on the managed entity" do
    personal
    recipients_form = form_on(managed, :completed, tin_hash: "abc", completed_at: 1.day.ago)
    organizations_form = form_on(managed, :completed, :manual, tin_hash: "abc", source: :manual)

    process

    expect(recipients_form.reload.legal_entity).to eq(managed)
    expect(organizations_form.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to be_nil
  end

  it "leaves everything as it is when a personal form's TIN isn't the recipient's personal entity's" do
    personal
    managed.update_columns(tin_hash: nil)
    form = form_on(managed, :completed, tin_hash: "xyz", entity_type: :person)

    expect { process }.not_to(change { recipient.legal_entities.count })

    expect(form.reload.legal_entity).to eq(managed)
    expect(personal.reload.tin_hash).to eq("abc")
    expect(managed.tax_legal_entity).to be_nil
  end

  it "creates a user for the payee's email when there isn't one, and puts the form on their personal entity" do
    payee.update_columns(email: "new-recipient@example.com")
    form = form_on(managed, :completed, tin_hash: "abc")

    expect { process }.to change(User, :count).by(1)

    user = User.find_by!(email: "new-recipient@example.com")
    personal = user.personal_legal_entity
    expect(personal.tin_hash).to eq("abc")
    expect(form.reload.legal_entity).to eq(personal)
    expect(managed.tax_legal_entity).to eq(personal)
  end

  it "lets a pending payment go out once the moved form makes the managed entity payable" do
    managed.payout_methods.create!(
      details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "87654321", routing_number: "021000021"),
      default: true
    )
    payment = create(:payment, payee:)
    personal
    form_on(managed, :completed, tin_hash: "abc", tin_verified: true)

    expect_any_instance_of(Payment).to receive(:create_payment_attempt!)

    process

    expect(payment.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to eq(personal)
  end

  it "discards a form filed before the payee's email changed instead of moving it", versioning: true do
    personal
    stale = form_on(managed, :completed, tin_hash: "zzz", created_at: 2.days.ago)
    payee.update!(email: recipient.email.sub("@", "+typo@"))
    payee.update!(email: recipient.email)

    process

    expect(stale.reload).to be_discarded
    expect(stale.legal_entity).to eq(managed)
    expect(LegalEntity.where(tin_hash: "zzz")).to be_empty
  end

  describe ".collection" do
    it "includes unlinked managed entities holding a form with a TIN that isn't the organization's" do
      form_on(managed, :completed, tin_hash: "abc")

      linked = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: linked, email: recipient.email)
      linked.link_tax_legal_entity!(personal)
      form_on(linked, :completed, tin_hash: "abc")

      only_manual = create(:legal_entity, :person, managing_event: event)
      form_on(only_manual, :completed, :manual, tin_hash: "abc", source: :manual)

      no_tin = create(:legal_entity, :person, managing_event: event)
      form_on(no_tin, :sent)

      form_on(personal, :completed, tin_hash: "abc")

      expect(described_class.collection).to contain_exactly(managed)
    end
  end
end
