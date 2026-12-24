# frozen_string_literal: true

require "rails_helper"

# hcb.hackclub.com/directory replaces hackclub.com/fiscal-sponsorship/directory, and lists
# the same organizations as the directory API (Event.directory).
RSpec.describe "Organization directory", type: :request do
  include DonationSupport

  let(:hackathon) { EventTag.find_or_create_by!(name: EventTag::Tags::HACKATHON) }
  let(:robotics) { EventTag.find_or_create_by!(name: EventTag::Tags::ROBOTICS_TEAM) }
  let(:climate_directory) { EventTag.find_or_create_by!(name: EventTag::Tags::CLIMATE, purpose: "directory") }

  def listed_names
    Nokogiri::HTML(response.body).css("[data-directory-org]").map { |el| el["data-directory-org"] }
  end

  it "offers Apply to visitors and respects their HCB theme" do
    cookies[:theme] = "dark"
    get directory_path

    page = Nokogiri::HTML(response.body)
    expect(page.at_css("html")["data-dark"]).to eq("true")
    assert_select ".hcb-subnav a[href=?]", new_application_path, text: "Apply"
    assert_select "footer a[aria-current=page][href=?]", directory_path
    assert_select ".hcb-sub-signin[href=?]:not([data-modal])", auth_users_path, text: "Sign in"
    assert_select "form[action=?]", logins_path, count: 0
  end

  it "links signed-in visitors to the dashboard and marketing home" do
    user = create(:user)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    get directory_path
    assert_select ".hcb-subnav a[href=?]", root_path, text: "Dashboard"
    assert_select ".hcb-sub-brand[href=?]", home_path
    assert_select ".hcb-subnav a[href=?]", auth_users_path, count: 0
  end

  it "lists only directory organizations, hiding opted-out, hidden, demo and private ones" do
    create(:event, name: "Listed Hackathon", event_tags: [hackathon])
    create(:event, name: "Opted Out", is_indexable: false, event_tags: [hackathon])
    create(:event, name: "Hidden Org", hidden_at: Time.current, event_tags: [hackathon])
    create(:event, name: "Demo Org", demo_mode: true, event_tags: [hackathon])
    create(:event, name: "Private Org", is_public: false, event_tags: [hackathon])
    create(:event, name: "Private Climate", is_public: false, event_tags: [climate_directory])
    create(:event, name: "Untagged Org")

    get directory_path

    expect(response).to have_http_status(:ok)
    expect(response.headers["X-Robots-Tag"]).to be_nil
    expect(Nokogiri::HTML(response.body).at_css(".directory__featured")).to be_nil
    expect(listed_names).to contain_exactly("Listed Hackathon", "Private Climate")

    get "/api/v3/directory/organizations"
    expect(response.parsed_body.pluck("name")).to contain_exactly("Listed Hackathon", "Private Climate")
  end

  it "links only transparent organizations to HCB and keeps private slugs out of the page" do
    public_org = create(:event, event_tags: [hackathon])
    external = create(:event, is_public: false, event_tags: [climate_directory], website: "https://example.org")
    unlinked = create(:event, is_public: false, event_tags: [climate_directory])

    get directory_path

    links = Nokogiri::HTML(response.body).css("[data-directory-org] a").map { |link| link["href"] }
    expect(links).to contain_exactly(event_path(public_org), external.website)
    expect(response.body).not_to include(external.slug)
    expect(response.body).not_to include(unlinked.slug)
  end

  it "shows team and donation stats only on transparent cards" do
    stub_donation_payment_intent_creation
    public_org = create(:event, name: "Open Hack", event_tags: [hackathon])
    private_org = create(:event, name: "Climate Club", is_public: false, event_tags: [climate_directory])
    [public_org, private_org].each do |event|
      create(:organizer_position, event:)
      create(:donation, event:, aasm_state: "deposited")
    end

    get directory_path

    page = Nokogiri::HTML(response.body)
    stats = page.at_css('[data-directory-org="Open Hack"] [data-directory-stats]')
    expect(stats.text.squish).to include("1 member", "1 donation $12.34")
    private_card = page.at_css('[data-directory-org="Climate Club"]')
    expect(private_card.css("[data-directory-stats]")).to be_empty
    expect(private_card.text).not_to include("$12.34", "member")
  end

  it "filters by category, region and search" do
    create(:event, name: "Paris Hack", country: "FR", description: "A weekend in Paris", event_tags: [hackathon])
    create(:event, name: "Ohio Bots", country: "US", event_tags: [robotics])
    create(:event, name: "Sydney Hack", country: "AU", event_tags: [hackathon])

    get directory_path(category: "hackathons")
    expect(listed_names).to contain_exactly("Paris Hack", "Sydney Hack")

    get directory_path(region: "asia-oceania")
    expect(listed_names).to contain_exactly("Sydney Hack")

    get directory_path(q: "weekend")
    expect(listed_names).to contain_exactly("Paris Hack")

    get directory_path(category: "nonsense", region: "nowhere")
    expect(listed_names).to contain_exactly("Paris Hack", "Ohio Bots", "Sydney Hack")
  end

  it "counts only listed organizations and distinct known countries" do
    create_list(:event, 2, country: "US", event_tags: [hackathon])
    create(:event, country: "CA", event_tags: [robotics])
    create(:event, country: "FR", is_indexable: false, event_tags: [hackathon])

    get directory_path(category: "robotics-teams")
    expect(Nokogiri::HTML(response.body).at_css("h1 + p").text.squish).to include("3 organizations across 2 countries")
  end

  it "sorts by name or most recent activation, falling back to creation time" do
    create(:event, name: "Zulu", activated_at: 1.year.ago, event_tags: [robotics])
    create(:event, name: "Alpha", activated_at: 2.years.ago, event_tags: [robotics])
    create(:event, name: "Bravo", activated_at: nil, event_tags: [hackathon])

    get directory_path(sort: "name")
    expect(listed_names).to eq(%w[Alpha Bravo Zulu])

    get directory_path(sort: "newest")
    expect(listed_names).to eq(%w[Bravo Zulu Alpha])

    get directory_path(sort: "invalid") # falls back to the shuffled default
    expect(listed_names).to match_array(%w[Alpha Bravo Zulu])
  end

  it "lists organizations with a logo and a description, then one of them, first by default" do
    create(:event, name: "Alpha", event_tags: [robotics])
    create(:event, name: "Bravo", description: "Builds robots", event_tags: [robotics])
    create(:event, name: "Charlie", description: "Builds robots too", event_tags: [robotics]).logo.attach(io: File.open(Rails.root.join("spec/fixtures/files/receipt.png")), filename: "receipt.png")

    get directory_path
    expect(listed_names).to eq(%w[Charlie Bravo Alpha])

    logo = Nokogiri::HTML(response.body).at_css("[data-directory-org] img")
    expect(logo["src"]).to start_with("/rails/active_storage/representations/proxy/")
    expect(logo["loading"]).not_to eq("lazy")
  end

  it "shuffles the recommended order per visit and keeps it across pages" do
    stub_const("DirectoryController::PER_PAGE", 2)
    5.times { |i| create(:event, name: "Org #{i}", description: "Builds things", event_tags: [robotics]) }

    orders = 5.times.map do
      get directory_path
      listed_names
    end
    expect(orders.uniq.size).to be > 1

    get directory_path(seed: "42")
    seed_link = Nokogiri::HTML(response.body).css("a[href*='page=2']").first["href"]
    expect(seed_link).to include("seed=42")
    pages = (1..3).flat_map do |page|
      get directory_path(seed: "42", page:)
      listed_names
    end
    expect(pages).to match_array((0..4).map { |i| "Org #{i}" })
  end

  it "filters to open finances and ignores invalid filter values" do
    create(:event, name: "Open", event_tags: [hackathon])
    create(:event, name: "Closed", is_public: false, event_tags: [climate_directory])

    get directory_path(transparent: "1")
    expect(listed_names).to eq(["Open"])

    get directory_path(transparent: "no", donations: "anything")
    expect(listed_names).to match_array(%w[Closed Open])
  end

  it "offers one donation link only for transparent directory organizations with available pages" do
    available = create(:event, donation_page_enabled: true, event_tags: [hackathon])
    create(:event, donation_page_enabled: false, event_tags: [hackathon])
    create(:event, donation_page_enabled: true, financially_frozen: true, event_tags: [hackathon])
    create(:event, donation_page_enabled: true, plan_type: Event::Plan::CardsOnly, event_tags: [robotics])
    create(:event, donation_page_enabled: true, is_indexable: false, event_tags: [hackathon])
    private_org = create(:event, donation_page_enabled: true, is_public: false, event_tags: [climate_directory])

    get directory_path(donations: "1")

    expect(listed_names).to eq([available.name])
    links = Nokogiri::HTML(response.body).css("[data-directory-org] a")
    expect(links.map { |link| link["href"] }).to eq([start_donation_donations_path(available)])
    expect(links.first["aria-label"]).to eq("Donate to #{available.name}")
    expect(response.body).not_to include(private_org.slug)
  end

  it "keeps the combined filters and sort across pages and resets the page on form submission" do
    stub_const("DirectoryController::PER_PAGE", 1)
    create(:event, name: "Paris Hack", country: "FR", activated_at: 1.year.ago, event_tags: [hackathon])
    create(:event, name: "Zurich Hack", country: "CH", activated_at: 1.day.ago, event_tags: [hackathon])
    create(:event, name: "Austin Hack", country: "US", event_tags: [hackathon])
    filters = { q: "Hack", category: "hackathons", region: "europe", sort: "newest", donations: "1", transparent: "1" }

    get directory_path(filters)
    expect(listed_names).to eq(["Zurich Hack"])
    get Nokogiri::HTML(response.body).at_css('a[rel="next"]')["href"]
    expect(listed_names).to eq(["Paris Hack"])

    form = Nokogiri::HTML(response.body).at_css('form[role="search"]')
    expect(form["method"]).to eq("get")
    expect(form["action"]).to eq(directory_path)
    expect(form.at_css('[name="page"]')).to be_nil
    expect(form.at_css('[name="q"]')["value"]).to eq("Hack")
    expect(form.css("option[selected]").map { |el| el["value"] }).to contain_exactly("europe", "hackathons", "newest")
    expect(form.css("input[checked]").map { |el| el["name"] }).to contain_exactly("donations", "transparent")
    expect(form.at_css("a")["href"]).to eq(directory_path)
  end

  context "with staff picks" do
    let(:featured) { EventTag.find_or_create_by!(name: EventTag::Tags::FEATURED, purpose: "directory") }

    it "features only eligible organizations with the directory tag, once across pages" do
      stub_const("DirectoryController::PER_PAGE", 2)
      create(:event, name: "Alpha", event_tags: [hackathon, EventTag.create!(name: "Featured", purpose: "other")])
      create(:event, name: "Zulu", event_tags: [hackathon, featured])
      create(:event, name: "Unlisted", event_tags: [featured])
      create(:event, name: "Hidden", hidden_at: Time.current, event_tags: [hackathon, featured])
      create(:event, name: "Opted out", is_indexable: false, event_tags: [robotics, featured])
      private_org = create(:event, name: "Climate", slug: "private-staff-pick", is_public: false, event_tags: [climate_directory, featured])

      get directory_path

      expect(listed_names).to eq(%w[Climate Zulu])
      picks = Nokogiri::HTML(response.body).css(".directory__featured [data-directory-org]")
      expect(picks.size).to eq(2)
      expect(picks.first.css("a, [data-directory-stats]")).to be_empty
      expect(response.body).not_to include(private_org.slug)

      get directory_path(page: 2)
      expect(listed_names).to eq(["Alpha"])
      expect(Nokogiri::HTML(response.body).at_css(".directory__featured")).to be_nil
    end

    it "uses a banner only when it is public on an available donation page" do
      visible = create(:event, name: "Visible banner", event_tags: [hackathon, featured])
      disabled = create(:event, name: "Disabled banner", donation_page_enabled: false, event_tags: [hackathon, featured])
      [visible, disabled].each do |event|
        event.donation_header_image.attach(io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "banner.png", content_type: "image/png")
      end

      get directory_path

      banners = Nokogiri::HTML(response.body).css(".directory-card__banner")
      expect(banners.size).to eq(1)
      expect(banners.first.parent["data-directory-org"]).to eq("Visible banner")
    end

    it "returns picks to the regular results while searching, filtering or sorting" do
      create(:event, name: "Paris Hack", country: "FR", event_tags: [hackathon, featured])
      [{ q: "Paris" }, { category: "hackathons" }, { region: "europe" }, { transparent: "1" }, { donations: "1" }, { sort: "newest" }, { sort: "name" }].each do |filter|
        get directory_path(filter)
        expect(listed_names).to eq(["Paris Hack"])
        expect(Nokogiri::HTML(response.body).at_css(".directory__featured")).to be_nil
      end
    end
  end
end
