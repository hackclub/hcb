# frozen_string_literal: true

module LoginsHelper
  HACKATHONS = [
    {
      name: "Assemble",
      time: "Summer 2022",
      slug: "assemble",
      background: "url('https://cdn.hackclub.com/019c3145-9292-72ce-9c97-6e2fbddcc559/crowd.jpeg')"
    }
  ].map do |hackathon|
    hackathon[:url] = "/#{hackathon[:slug]}"

    hackathon
  end.freeze

  def sample_hackathon
    HACKATHONS.sample(1, random: Random.new(Time.now.to_i / 5.minutes)).first
  end

end
