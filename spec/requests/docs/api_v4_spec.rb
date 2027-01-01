# frozen_string_literal: true

require "rails_helper"

RSpec.describe "v4 API docs" do
  http_methods = %w[get post put patch delete]

  let(:document) { YAML.load_file(Rails.root.join("config/openapi/v4.yaml")) }

  # { "GET /cards/{}" => #<Operation> }
  let(:documented) do
    document["paths"].flat_map do |path, item|
      item.slice(*http_methods).map { |verb, operation| [endpoint(verb, path.gsub(/{\w+}/, "{}")), operation] }
    end.to_h
  end

  # { "GET /cards/{}" => #<ActionDispatch::Journey::Route> }
  let(:routed) do
    Rails.application.routes.routes.filter_map do |route|
      path = route.path.spec.to_s.delete_suffix("(.:format)")
      next unless path.start_with?("/api/v4/")
      # Doorkeeper's own routes, and the catch-all that returns a 404
      next if path.start_with?("/api/v4/oauth") || path.include?("*")
      # Rails routes PUT to the same action as PATCH
      next if route.verb == "PUT"

      [endpoint(route.verb, path.delete_prefix("/api/v4").gsub(/:\w+/, "{}")), route]
    end.to_h
  end

  def endpoint(verb, path)
    "#{verb.upcase} #{path}"
  end

  it "is a valid OpenAPI document" do
    errors = JSONSchemer.openapi(document).validate.map { |error| error["error"] }

    expect(errors).to be_empty
  end

  it "resolves every reference" do
    references = []
    collect = lambda do |node|
      case node
      when Hash
        references << node["$ref"] if node["$ref"].is_a?(String)
        node.each_value(&collect)
      when Array
        node.each(&collect)
      end
    end
    collect.call(document)

    unresolved = references.uniq.reject { |reference| document.dig(*reference.delete_prefix("#/").split("/")) }

    expect(unresolved).to be_empty
  end

  it "only links to operations that exist" do
    linked = document.to_json.scan(/v4\/operations\/(\w+)/).flatten.uniq

    expect(linked - documented.values.pluck("operationId")).to be_empty
  end

  it "documents every endpoint" do
    expect(routed.keys - documented.keys).to be_empty
  end

  it "only documents endpoints that exist" do
    oauth, api = documented.keys.partition { |key| key.include?(" /oauth/") }

    expect(api - routed.keys).to be_empty
    oauth.each do |key|
      verb, path = key.split
      expect { Rails.application.routes.recognize_path("/api/v4#{path}", method: verb) }.not_to raise_error
    end
  end

  it "documents the scopes each endpoint requires" do
    expected = routed.transform_values do |route|
      controller = "#{route.defaults[:controller].camelize}Controller".constantize
      requirements = controller.instance_variable_get(:@oauth_requirements) || {}

      requirements.fetch(route.defaults[:action].to_sym, []).sort
    end
    actual = documented.slice(*routed.keys).transform_values do |operation|
      operation.fetch("security", document["security"]).sole.fetch("oauth2").sort
    end

    expect(actual).to eq(expected.slice(*actual.keys))
  end

  it "describes every scope" do
    described = document.dig("components", "securitySchemes", "oauth2", "flows", "authorizationCode", "scopes").keys
    used = documented.values.pluck("security").compact.flatten.pluck("oauth2").flatten.uniq

    expect(used - described).to be_empty
  end

  it "gives every operation a unique ID" do
    ids = documented.values.pluck("operationId")

    expect(ids).to all(be_present)
    expect(ids).to eq(ids.uniq)
  end

  it "serves the viewer" do
    get "/docs/api/v4"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(%(apiDescriptionUrl="/docs/api/v4/openapi.yaml"))
  end

  it "serves the viewer's nested pages" do
    get "/docs/api/v4/operations/getCard"

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("<elements-api")
  end

  it "serves the document" do
    get "/docs/api/v4/openapi.yaml"

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/yaml")
    expect(YAML.load(response.body)).to eq(document)
  end
end
