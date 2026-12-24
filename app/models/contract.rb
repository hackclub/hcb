# frozen_string_literal: true

# == Schema Information
#
# Table name: contracts
#
#  id                   :bigint           not null, primary key
#  aasm_state           :string           not null
#  cosigner_email       :string
#  deleted_at           :datetime
#  external_service     :integer
#  include_videos       :boolean
#  prefills             :jsonb
#  signed_at            :datetime
#  type                 :string           not null
#  void_at              :datetime
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  contractable_id      :bigint
#  contractable_type    :string
#  document_id          :bigint
#  external_id          :string
#  external_template_id :string
#  reissue_of_id        :bigint
#
# Indexes
#
#  index_contracts_on_contractable   (contractable_type,contractable_id)
#  index_contracts_on_document_id    (document_id)
#  index_contracts_on_reissue_of_id  (reissue_of_id)
#
# Foreign Keys
#
#  fk_rails_...  (document_id => documents.id)
#
class Contract < ApplicationRecord
  include AASM
  include Commentable

  include Hashid::Rails
  hashid_config salt: ""
  def self.inherited(subclass)
    # Force STI subclasses to use the same hashid configuration to ensure no
    # salt is used.
    super
    subclass.instance_variable_set(:@hashid_configuration, hashid_configuration)
  end

  acts_as_paranoid
  has_paper_trail

  belongs_to :document, optional: true
  belongs_to :contractable, polymorphic: true

  belongs_to :reissue_of, optional: true, class_name: "Contract"
  has_one :reissued_contract, foreign_key: :reissue_of_id, inverse_of: :reissue_of, class_name: "Contract"

  has_one :organizer_position, required: false, foreign_key: :fiscal_sponsorship_contract_id, inverse_of: :fiscal_sponsorship_contract
  has_many :parties, dependent: :destroy

  validate :one_non_void_contract

  validates_email_format_of :cosigner_email, allow_nil: true, allow_blank: true
  normalizes :cosigner_email, with: ->(cosigner_email) { cosigner_email.strip.downcase }
  validates :cosigner_email, nondisposable: true, on: :create

  validate :reissue_of_is_voided

  # Always create HCB's party on all contracts
  # Contracts for subevents can be issued by non-admins, so fallback to system user in those cases
  after_create do
    whodunnit = PaperTrail.request.whodunnit
    whodunnit_user = whodunnit.present? ? User.find(whodunnit) : nil

    user = User.system_user
    if whodunnit_user&.admin?
      user = whodunnit_user
    end
    parties.create!(user:, role: :hcb)
  end

  before_destroy do
    mark_voided! if may_mark_voided?
  end

  aasm timestamps: true, requires_lock: true do
    state :pending, initial: true
    state :sent
    state :signed
    state :voided

    event :mark_sent do
      transitions from: :pending, to: :sent
      after_commit do |reissue_messages = {}|
        if reissue_messages.values.any?(&:present?)
          reissue_messages.each do |role, message|
            party(role)&.notify_reissued(message:) if message.present?
          end
          notifiable_parties.each(&:schedule_reminders) if contractable.contract_remind_when_reissued
        elsif contractable.contract_notify_when_sent
          notifiable_parties.each(&:notify)
          notifiable_parties.each(&:schedule_reminders)
        end
      end
    end

    event :mark_signed do
      transitions from: [:pending, :sent], to: :signed
      after do
        contractable.on_contract_signed(self)
      end
    end

    event :mark_voided do
      transitions from: [:pending, :sent], to: :voided
      after do |options = {}|
        archive_on_docuseal!
        contractable.on_contract_voided(self) unless options[:reissuing]
      end
    end
  end

  enum :external_service, {
    docuseal: 0,
    manual: 999 # used to backfill contracts
  }, prefix: :sent_with

  scope :not_voided, -> { where.not(aasm_state: :voided) }

  has_many :party_users, through: :parties, source: :user

  include PgSearch::Model
  pg_search_scope :search_parties, associated_against: {
    parties: :external_email,
    party_users: [:full_name, :email]
  }

  def docuseal_document
    docuseal_client.get("submissions/#{external_id}").body
  end

  def payload
    # This method should be overwritten in subclasses of Contract
    raise NotImplementedError, "The #{self.class.name} model hasn't implemented its own contract payload data."
  end

  def required_roles
    # This method should be overwritten in subclasses of Contract
    raise NotImplementedError, "The #{self.class.name} model hasn't implemented its own required roles"
  end

  def permitted_roles
    # This method should be overwritten in subclasses of Contract.
    # It is the superset of roles this contract type can have; required_roles
    # must be a subset of it.
    raise NotImplementedError, "The #{self.class.name} model hasn't implemented its own permitted roles"
  end

  def send!(reissue_messages: {})
    raise ArgumentError, "can only send contracts when pending" unless pending?

    existing_roles = parties.map(&:role)
    missing_roles = required_roles.select { |role| existing_roles.exclude? role }
    raise ArgumentError, "contract missing required roles: #{missing_roles.join ", "}" unless missing_roles.empty?

    send_using_docuseal! unless sent_with_manual?

    mark_sent!(reissue_messages)
  end

  def event
    contractable.contract_event
  end

  def event_name
    event&.name.presence || prefills&.fetch("name", nil).presence || contractable.try(:name).presence || "your project"
  end

  def agreement_name
    # Overridden in subclasses
    "agreement"
  end

  def standard_fiscal_sponsorship?
    # Overridden in Contract::FiscalSponsorship
    false
  end

  def redirect_path
    contractable.contract_redirect_path
  end

  def party(role)
    parties.find_by(role:)
  end

  def notifiable_parties
    parties.not_hcb
  end

  def on_party_signed(party)
    if parties.all?(&:signed?)
      mark_signed!
    elsif parties.not_hcb.all?(&:signed?) && contractable.contract_notify_hcb?
      party(:hcb).notify
      party(:hcb).schedule_reminders
    end

    contractable.on_contract_party_signed(party)
  end

  def docuseal_submission_url
    "https://docuseal.com/submissions/#{external_id}"
  end

  # Adding this back temporarily while we work on fixing missing parties
  def signee_docuseal_url
    "https://docuseal.co/s/#{docuseal_document["submitters"].select { |s| s["role"] == "Contract Signee" }[0]["slug"]}"
  end

  def create_document!
    raise ArgumentError, "Cannot create document as contract does not have an associated event" if event.nil?

    document = Document.new(
      event:,
      name: document_name,
      category: document_category
    )
    contract_document = docuseal_document["documents"][0]

    response = Faraday.get(contract_document["url"]) do |req|
      req.headers["X-Auth-Token"] = Credentials.fetch(:DOCUSEAL)
    end

    document.file.attach(
      io: StringIO.new(response.body),
      filename: "#{contract_document["name"]}.pdf"
    )

    document.user = party(:hcb).user
    document.save!
    update!(document:)
  end

  def reissue?
    reissue_of_id.present?
  end

  def latest_reissued_contract
    current = reissued_contract
    seen = Set[id]

    while current && seen.add?(current.id)
      next_contract = current.reissued_contract
      return current if next_contract.nil?

      current = next_contract
    end

    nil
  end

  def inline_documents?
    prefills&.dig("documents").present?
  end

  private

  def docuseal_client
    @docuseal_client || begin
      Faraday.new(url: "https://api.docuseal.co/") do |faraday|
        faraday.response :json
        faraday.response :raise_error
        faraday.adapter Faraday.default_adapter
        faraday.headers["X-Auth-Token"] = Credentials.fetch(:DOCUSEAL)
        faraday.headers["Content-Type"] = "application/json"
      end
    end
  end

  def send_using_docuseal!
    # /submissions/pdf combines our template with inline documents versus
    # the standard /submissions
    endpoint = inline_documents? ? "/submissions/pdf" : "/submissions"

    response = docuseal_client.post(endpoint) do |req|
      req.body = payload.to_json
    end

    external_id = inline_documents? ? response.body["id"] : response.body.first["submission_id"]
    update(external_service: :docuseal, external_id:)

    submitters = docuseal_document["submitters"]

    parties.each do |party|
      slug = submitters.select { |s| s["role"] == party.docuseal_role }&.[](0)&.[]("slug")

      if slug.present?
        party.update!(external_id: slug)
      else
        Rails.error.unexpected("Contract Party (#{party.id}) role and/or slug missing in DocuSeal.")
      end
    end
  end

  def archive_on_docuseal!
    return if external_id.blank?

    docuseal_client.delete("/submissions/#{external_id}")
  end

  def one_non_void_contract
    if contractable.contracts.not_voided.excluding(self).any?
      self.errors.add(:base, "source already has a contract!")
    end
  end

  # Overridden in inherited classes
  def document_name
    "Contract with #{party(:signee).user.full_name}"
  end

  def document_category
    :general
  end

  def reissue_of_is_voided
    if reissue_of.present? && !reissue_of.voided?
      errors.add(:reissue_of, "must be voided")
    end
  end

end
