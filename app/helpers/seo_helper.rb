# frozen_string_literal: true

# Structured data shared by HCB's public pages. The `@id`s match the ones
# hackclub.com/fiscal-sponsorship publishes, so search engines and AI agents
# read both sites as describing the same organization and the same service.
module SeoHelper
  HACK_CLUB_ID = "https://hackclub.com/#organization"
  HCB_SERVICE_ID = "https://hackclub.com/fiscal-sponsorship#hcb"
  HCB_WEBSITE_ID = "https://hcb.hackclub.com/#website"

  # Hack Club (legally The Hack Foundation) is the 501(c)(3). HCB is the
  # platform it operates, so HCB is never described as the charity itself.
  def hack_club_json_ld
    {
      "@type": "Organization",
      "@id": HACK_CLUB_ID,
      name: "Hack Club",
      legalName: "The Hack Foundation",
      url: "https://hackclub.com",
      logo: "https://assets.hackclub.com/flag-standalone.png",
      nonprofitStatus: "https://schema.org/Nonprofit501c3",
      taxID: "81-2908499",
      identifier: { "@type": "PropertyValue", propertyID: "EIN", value: "81-2908499" },
      sameAs: [
        "https://github.com/hackclub",
        "https://en.wikipedia.org/wiki/Hack_Club",
        "https://www.wikidata.org/wiki/Q98127305",
        "https://the.hackfoundation.org/",
        "https://projects.propublica.org/nonprofits/organizations/812908499",
      ],
    }
  end

  def hcb_service_json_ld
    {
      "@type": "Service",
      "@id": HCB_SERVICE_ID,
      name: "HCB",
      alternateName: "HCB by Hack Club",
      serviceType: "Fiscal sponsorship",
      url: "https://hackclub.com/fiscal-sponsorship",
      logo: "https://hcb.hackclub.com/brand/hcb-icon-icon-original.png",
      sameAs: ["https://hcb.hackclub.com", "https://github.com/hackclub/hcb"],
      provider: { "@id": HACK_CLUB_ID },
      audience: [
        "Adult-led charitable projects and nonprofits",
        "AI safety research, policy, and event teams",
        "Teen-led and college student-led projects",
        "Foundations and grantmakers",
      ].map { |audience_type| { "@type": "Audience", audienceType: audience_type } },
    }
  end

  def hcb_website_json_ld
    {
      "@type": "WebSite",
      "@id": HCB_WEBSITE_ID,
      name: "HCB",
      alternateName: "HCB by Hack Club",
      url: "https://hcb.hackclub.com",
      publisher: { "@id": HACK_CLUB_ID },
      about: { "@id": HCB_SERVICE_ID },
    }
  end

  def web_page_json_ld(url:, name:, description: nil, **extra)
    {
      "@type": "WebPage",
      "@id": url,
      url:,
      name:,
      description:,
      isPartOf: { "@id": HCB_WEBSITE_ID },
      publisher: { "@id": HACK_CLUB_ID },
      **extra,
    }.compact
  end

  # Wraps page-specific nodes with the organization, service, and website they
  # refer to. json_escape keeps text from closing the script tag.
  def json_ld_tag(*nodes)
    graph = [hack_club_json_ld, hcb_service_json_ld, hcb_website_json_ld, *nodes]
    json = { "@context": "https://schema.org", "@graph": graph }.to_json

    tag.script(json_escape(json).html_safe, type: "application/ld+json") # rubocop:disable Rails/OutputSafety
  end

end
