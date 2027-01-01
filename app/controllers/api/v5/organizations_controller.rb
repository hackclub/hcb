# frozen_string_literal: true

module Api
  module V5
    class OrganizationsController < ApplicationController
      EXPAND = { parent: "organizations:read" }.freeze
      IMAGES = %w[image/png image/jpeg].freeze
      # Parameter to attachment and what it may be
      UPLOADS = {
        logo_upload_id: [:logo, IMAGES],
        background_image_upload_id: [:background_image, [*IMAGES, "image/gif"]],
        card_logo_upload_id: [:stripe_card_logo, IMAGES],
      }.freeze

      operation :index, "organizations.list", scope: "organizations:read", anonymous: true, paginated: true, public_collection: true,
                                              organization: :none, expand: EXPAND
      operation :show, "organizations.retrieve", scope: "organizations:read", anonymous: true, expand: EXPAND
      operation :create, "organizations.create", scope: "organizations:write", confirmation: :required, rule: :create_sub_organization?, expand: EXPAND
      operation :update, "organizations.update", scope: "organizations:write", confirmation: :none, rule: :update?, expand: EXPAND
      operation :enable_transparency, "organizations.enable_transparency", scope: "organizations:write", confirmation: :required, rule: :change_transparency?,
                                                                           state: :can_enable_transparency?, noop_if: :is_public?, expand: EXPAND
      operation :disable_transparency, "organizations.disable_transparency", scope: "organizations:write", confirmation: :none, rule: :change_transparency?,
                                                                             state: :can_disable_transparency?, noop_if: :not_public?, expand: EXPAND

      def index
        refuse_contradictions
        parent = find_visible!(Event, v5_params[:parent_id], param: "parent_id") if v5_params[:parent_id]
        acts_on(parent) if parent

        organizations = v5_scope(parent ? parent.subevents : Event.all, scope: list_scope)
        @organizations = paginate(filter(organizations).includes(:plan, :config, :event_tags, :parent, *attachments, :event_scoped_tags_events))
        @organization_roles = OrganizationRoles.for(policy_user, @organizations.records)
      end

      def show
        load!(Event, organization: :itself)
      end

      def create
        @organization = EventService::Create.new(
          name: v5_params[:name], emails: [v5_params[:organizer_email]], cosigner_email: v5_params[:cosigner_email], is_signee: true,
          country: v5_params[:country], point_of_contact_id: User.system_user.id, invited_by: current_user, is_public: @parent.is_public,
          plan: @parent.config.subevent_plan.presence, risk_level: @parent.risk_level, parent_event: @parent, scoped_tags: @scoped_tags.map(&:id)
        ).run

        # Their role comes from the parent, and was worked out before this existed
        Current.role_at_least_cache = nil
        emit_location api_v5_organization_url(@organization.public_id)
        render :show, status: :created
      rescue ActiveRecord::RecordInvalid => e
        raise Api::V5::Error.validation_failed(e.record, names: e.record.is_a?(Event) ? public_param_names : { email: "organizer_email" })
      end

      def update
        files = {}
        Event.transaction do
          UPLOADS.each do |param, (attachment, accept)|
            next unless v5_params.key?(param)

            files[attachment] = v5_params[param] && consume_upload!(v5_params[param], param: param.to_s, accept:, max_bytes: 10.megabytes).file.blob
          end
          @organization.update!(files)
          @organization.config.save!
        end
        render :show
      rescue Errors::InvalidStripeCardLogoError
        raise Api::V5::Error.new(422, "provider_declined", "This image can't be printed on cards.", param: "card_logo_upload_id")
      end

      def enable_transparency
        @organization.update!(is_public: true)
        render :show
      end

      def disable_transparency
        @organization.update!(is_public: false, is_indexable: false)
        render :show
      end

      private

      def attachments = Event::API_FILES.map { |name| { "#{name}_attachment": :blob } }

      def refuse_contradictions
        if policy_user.nil? && (param = %i[user_id hidden role transfer_destination].find { |name| v5_params.key?(name) })
          raise Api::V5::Error.invalid_request("#{param} needs a token.", param: param.to_s)
        end
        if v5_params[:transfer_destination] && (v5_params[:user_id] || v5_params[:parent_id])
          raise Api::V5::Error.invalid_request("transfer_destination can't be used with user_id or parent_id.", param: "transfer_destination")
        end
        return if v5_params[:user_id].in?([nil, "me", policy_user&.public_id])

        raise Api::V5::Error.not_found(param: "user_id")
      end

      def list_scope
        return :own if v5_params[:user_id]
        return :children if v5_params[:parent_id]
        return :transfer_destinations if v5_params[:transfer_destination]

        # Naming one finds it even where it isn't in the directory
        :visible if v5_params[:slug]
      end

      def filter(organizations)
        filters = v5_params
        organizations = organizations.where(id: with_slug(filters[:slug])) if filters[:slug]
        organizations = organizations.where("events.name ILIKE ?", "%#{Event.sanitize_sql_like(filters[:search])}%") if filters[:search]
        organizations = organizations.where(id: filters[:category].flat_map { |category| Event.unscoped.by_category(category).pluck(:id) }) if filters[:category]
        organizations = organizations.where(is_public: filters[:transparent]) if filters.key?(:transparent)
        organizations = hidden_or_not(organizations, filters[:hidden]) if filters.key?(:hidden)
        organizations = organizations.where(id: with_role(filters[:role])) if filters[:role]
        if filters[:scoped_tag_id]
          tag = find_visible!(Event::ScopedTag, filters[:scoped_tag_id], param: "scoped_tag_id")
          organizations = organizations.where(id: tag.event_scoped_tags_events.select(:event_id))
        end
        organizations
      end

      def with_slug(slug)
        current = Event.where("lower(slug) = ?", slug.downcase).pick(:id)
        current || FriendlyId::Slug.where(sluggable_type: "Event").where("lower(slug) = ?", slug.downcase).order(id: :desc).pick(:sluggable_id)
      end

      # Only the team knows that it's hidden, so to anyone else it isn't.
      def hidden_or_not(organizations, hidden)
        ids = Event.hidden.reorder(nil).where(id: event_ids_with_role("reader")).select(:id)

        hidden ? organizations.where(id: ids) : organizations.where.not(id: ids)
      end

      def with_role(roles)
        managers = event_ids_with_role("manager")
        members = event_ids_with_role("member") - managers

        { "manager" => managers, "member" => members, "reader" => event_ids_with_role("reader") - members - managers }.values_at(*roles).flatten
      end

      def event_ids_with_role(role) = Authz::Membership.event_ids_with_role(policy_user, role, within: api_access&.allowed_event_ids)

      def prepare_create
        @parent = find_visible!(Event, v5_params[:parent_id], param: "parent_id")
        acts_on(@parent)
        authorize_action!(@parent)
        refuse_demo!(@parent)
        @scoped_tags = Array(v5_params[:scoped_tag_ids]).uniq.map do |id|
          tag = find_visible!(Event::ScopedTag, id, param: "scoped_tag_ids")
          tag.parent_event_id == @parent.id ? tag : raise(Api::V5::Error.not_found(param: "scoped_tag_ids"))
        end
      end

      def validate_create
        organization = Event.new(name: v5_params[:name], parent: @parent, country: v5_params[:country], financially_frozen: true, point_of_contact: User.system_user)
        validate!(organization)
        %i[organizer_email cosigner_email].each { |param| check_email(param) }
      end

      def check_email(param)
        return if v5_params[param].nil? || ValidatesEmailFormatOf.validate_email_format(v5_params[param]).nil?

        raise Api::V5::Error.validation_failed([{ param: param.to_s, code: "invalid", message: "#{param.to_s.humanize} doesn't look like an email address." }])
      end

      def confirmation_summary_create
        "Create sub-organization #{v5_params[:name]} under #{@parent.name} and invite #{v5_params[:organizer_email]} as its signee"
      end

      def prepare_update = load!(Event, organization: :itself)

      def validate_update
        attributes = v5_params.slice(:short_name, :description, :website, :address, :public_message)
        attributes[:is_indexable] = v5_params[:indexable] if v5_params.key?(:indexable)
        attributes[:slug] = ActiveSupport::Inflector.parameterize(v5_params[:slug]) if v5_params.key?(:slug)
        @organization.assign_attributes(attributes)
        @organization.config.contact_email = v5_params[:contact_email] if v5_params.key?(:contact_email)
        @organization.config.generate_monthly_announcement = v5_params[:monthly_announcement] if v5_params.key?(:monthly_announcement)

        # Saving would quietly leave it out instead
        if v5_params[:indexable] && !(@organization.is_public? && @organization.eligible_for_indexing?)
          raise Api::V5::Error.validation_failed([{ param: "indexable", code: "invalid", message: "This organization can't be listed in the directory." }])
        end

        validate!(@organization)
        validate!(@organization.config)
        UPLOADS.each do |param, (_, accept)|
          validate_upload!(v5_params[param], param: param.to_s, accept:, max_bytes: 10.megabytes) if v5_params[param]
        end
      end

      def prepare_enable_transparency = load!(Event, organization: :itself)
      def validate_enable_transparency = nil
      def confirmation_summary_enable_transparency = "Turn on transparency mode for #{@organization.name}: its balance, transactions and team become public"
      def prepare_disable_transparency = load!(Event, organization: :itself)

      def param_names = { is_indexable: "indexable", generate_monthly_announcement: "monthly_announcement" }

    end
  end
end
