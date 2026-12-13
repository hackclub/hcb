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

  it "moves the recipient's form to their entity with the same TIN and links the managed entity to it" do
    personal
    form = form_on(managed, :completed, tin_hash: "abc")

    process

    expect(form.reload.legal_entity).to eq(personal)
    expect(managed.tax_legal_entity).to eq(personal)
    expect(managed.latest_completed_tax_form).to eq(form)
  end

  it "discards a form still in progress on the managed entity once it's linked" do
    personal
    form_on(managed, :completed, tin_hash: "abc")
    in_progress = form_on(managed, :sent)

    process

    expect(in_progress.reload).to be_discarded
    expect(in_progress.legal_entity).to eq(managed)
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

    it "doesn't link an archived managed entity whose type would change" do
      managed.archive!
      personal
      form = form_on(managed, :completed, tin_hash: "abc", entity_type: :person)

      process

      expect(form.reload.legal_entity).to eq(personal)
      expect(managed.tax_legal_entity).to be_nil
      expect(managed.entity_type).to eq("business")
    end
  end

  it "leaves a form whose TIN none of the recipient's entities have" do
    personal
    form = form_on(managed, :completed, tin_hash: "xyz")

    process

    expect(form.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to be_nil
  end

  it "leaves a form whose entity type disagrees with the matching entity" do
    personal
    form = form_on(managed, :completed, tin_hash: "abc", entity_type: :business)

    process

    expect(form.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to be_nil
  end

  it "leaves forms the organization entered, and doesn't link while one is completed" do
    personal
    recipients_form = form_on(managed, :completed, tin_hash: "abc", completed_at: 1.day.ago)
    organizations_form = form_on(managed, :completed, :manual, tin_hash: "abc", source: :manual)

    process

    expect(recipients_form.reload.legal_entity).to eq(personal)
    expect(organizations_form.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to be_nil
  end

  it "leaves forms whose TIN more than one of the recipient's entities share" do
    personal
    create(:legal_entity, :business, name: "Sole prop", users: [recipient], tin_hash: "abc")
    managed.update!(entity_type: :corporation)
    form = form_on(managed, :completed, tin_hash: "abc", entity_type: nil)

    process

    expect(form.reload.legal_entity).to eq(managed)
    expect(managed.tax_legal_entity).to be_nil
  end

  it "ignores the recipient's archived entities" do
    personal.update!(archived_at: Time.current)
    form = form_on(managed, :completed, tin_hash: "abc")

    process

    expect(form.reload.legal_entity).to eq(managed)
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
