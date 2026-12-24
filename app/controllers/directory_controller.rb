# frozen_string_literal: true

# Public directory of organizations on HCB (replaces hackclub.com/fiscal-sponsorship/directory).
# Lists the same organizations as the directory API (Event.directory).
class DirectoryController < ApplicationController
  include LoginForm

  layout "marketing"
  before_action :prepare_login_form, unless: :signed_in?

  skip_before_action :signed_in_user
  skip_before_action :redirect_to_onboarding
  skip_verify_authorized
  after_action { response.delete_header("X-Robots-Tag") } # indexable, like the page it replaces

  PER_PAGE = 24

  CATEGORIES = {
    "hackathons"     => { label: "Hackathons", tag: EventTag::Tags::HACKATHON },
    "robotics-teams" => { label: "Robotics teams", tag: EventTag::Tags::ROBOTICS_TEAM },
    "climate"        => { label: "Climate", tag: EventTag::Tags::CLIMATE },
  }.freeze

  # ISO3166 continent names; the countries gem calls Oceania "Australia".
  REGIONS = {
    "north-america" => { label: "North America", continents: ["North America"] },
    "south-america" => { label: "South America", continents: ["South America"] },
    "europe"        => { label: "Europe", continents: ["Europe"] },
    "africa"        => { label: "Africa", continents: ["Africa"] },
    "asia-oceania"  => { label: "Asia & Oceania", continents: ["Asia", "Australia"] },
  }.freeze

  SORTS = { "recommended" => "Recommended", "name" => "Name (A–Z)", "newest" => "Newest on HCB" }.freeze

  def index
    @skip_layout_og_tags = true
    @category = params[:category] if CATEGORIES.key?(params[:category])
    @region = params[:region] if REGIONS.key?(params[:region])
    @query = params[:q].to_s.strip.first(100)
    @sort = SORTS.key?(params[:sort]) ? params[:sort] : "recommended"
    @donating = params[:donations] == "1"
    @transparent = params[:transparent] == "1"
    @filtered = @category || @region || @query.present? || @donating || @transparent || @sort != "recommended"

    directory = Event.directory.reorder(nil)
    @org_count, @country_count = directory.pick(Arel.sql("COUNT(*)"), Arel.sql("COUNT(DISTINCT country)"))
    orgs = filter(directory)
    featured_ids = @filtered ? [] : staff_picks(directory)

    # Keep staff picks in the same paginated set so each organization appears exactly once.
    orgs = orgs.in_order_of(:id, featured_ids, filter: false) if featured_ids.any?
    orgs = orgs.order(Arel.sql("COALESCE(events.activated_at, events.created_at) DESC")) if @sort == "newest"
    if @sort == "recommended"
      # A fresh shuffle per visit; the seed rides along in pagination links so pages don't repeat or skip.
      @seed = params[:seed].to_s.match?(/\A\d{1,9}\z/) ? params[:seed] : rand(1..999_999_999).to_s
      # Orgs with both a logo and a description first, then one of them, then neither.
      orgs = orgs.order(Arel.sql(Event.sanitize_sql_array([<<~SQL.squish, @seed])))
        (NOT EXISTS (SELECT 1 FROM active_storage_attachments asa WHERE asa.record_type = 'Event' AND asa.record_id = events.id AND asa.name = 'logo'))::int
          + (COALESCE(events.description, '') = '')::int,
        md5(events.id::text || ?)
      SQL
    end
    @organizations = orgs.with_attached_logo.preload(:event_tags).order(:name, :id).page(params[:page]).per(PER_PAGE)
    if featured_ids.any? && @organizations.first_page?
      @organizations = @organizations.with_attached_donation_header_image.preload(:plan)
    end
    @featured, @results = @organizations.partition { |org| featured_ids.include?(org.id) }

    load_stats
  end

  private

  def load_stats
    # Card stats come from figures transparent orgs already show publicly; private orgs get none.
    transparent_ids = @organizations.select(&:is_public?).map(&:id)
    @member_counts = OrganizerPosition.where(event_id: transparent_ids).group(:event_id).count
    donations = Donation.succeeded_and_not_refunded.where(event_id: transparent_ids).group(:event_id)
    @donation_counts = donations.count
    @donation_cents = donations.sum(:amount)
  end

  def staff_picks(directory)
    directory.joins(:event_tags)
             .where(event_tags: { name: EventTag::Tags::FEATURED, purpose: "directory" })
             .order(:name, :id).limit(2).pluck(:id)
  end

  def filter(orgs)
    orgs = orgs.where(id: Event.joins(:event_tags).where(event_tags: { name: CATEGORIES[@category][:tag] }).select(:id)) if @category
    orgs = orgs.where(country: countries_in(REGIONS[@region][:continents])) if @region
    orgs = orgs.where("events.name ILIKE :q OR events.description ILIKE :q", q: "%#{Event.sanitize_sql_like(@query)}%") if @query.present?
    orgs = orgs.transparent if @transparent || @donating
    return orgs unless @donating

    # Match Event#donation_page_available? before pagination. Never link a private slug.
    orgs.joins(:plan).where(donation_page_enabled: true, financially_frozen: false,
                            event_plans: { type: Event::Plan.that(:donations_enabled?).map(&:name) }).preload(:plan)
  end

  def countries_in(continents)
    Event.countries.keys.select { |code| continents.include?(ISO3166::Country[code]&.continent) }
  end

end
