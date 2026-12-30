# Second factor helpers (P1-ACCESS), as in Fleet Security.
module SecondFactorHelpers
  # A factor for the operator as setting up leaves it, without the pages. Returns [secret, plaintext recovery codes].
  def enrol_second_factor(operator, now: Time.current)
    secret = SecondFactors::Totp.generate_secret
    factor = SecondFactor.create!(operator:, secret:, enrolled_at: now)
    codes = SecondFactor.transaction { SecondFactors::RecoveryCodes.issue!(factor, now:) }
    [ secret, codes ]
  end

  # The code an authenticator shows at `at`, `offset` steps from then.
  def totp_code(secret, at: Time.current, offset: 0) = SecondFactors::Totp.code_at_step(secret, SecondFactors::Totp.step_at(at) + offset)
end

RSpec.configure { |config| config.include SecondFactorHelpers }

# The forms the code dialog takes (CODE-DIALOG).
module SecondFactorForms
  # Posts a marked form as a browser without the script would, with no code, and checks the page that answers: it posts to
  # the same action, for words, and carries exactly the fields the form had but its secrets. fill: what is typed in it.
  def expect_second_factor_form(form, words, fill: {}, secrets: {})
    expect(form["data-second-factor"]).to eq("true")
    expect(form.css("input[name=second_factor_code]")).to be_empty
    fields = form.css("input[name], select[name], textarea[name]").filter_map do |field|
      next if %w[authenticity_token _method].include?(field["name"]) || field["type"] == "submit" || (%w[checkbox radio].include?(field["type"]) && !field["checked"] && !fill.key?(field["name"]))

      [ field["name"], (fill.merge(secrets))[field["name"]] || field["value"].to_s ]
    end
    method = form.at_css("input[name=_method]")&.[]("value") || form["method"]
    public_send(method, form["action"], params: Rack::Utils.parse_nested_query(URI.encode_www_form(fields)))
    expect(response).to have_http_status(:forbidden)
    refused = Nokogiri::HTML(response.body)
    expect(refused.at_css("h1").text).to eq("Enter your code to #{words}")
    again = refused.at_css("main form")
    expect(again["action"]).to eq(form["action"])
    expect(again.at_css("input[name=_method]")&.[]("value") || again["method"]).to eq(method)
    carried = again.css("input[type=hidden]").map { [ _1["name"], _1["value"] ] }.reject { %w[authenticity_token _method second_factor_retyped[]].include?(_1.first) }
    expect(carried).to match_array(fields.reject { secrets.key?(_1.first) })
    secrets.each { |name, value| expect(again.at_css("[name='#{name}'][required]")).to be_present.and(satisfy { !response.body.include?(value) }) }
  end
end

RSpec.configure { |config| config.include SecondFactorForms, type: :request }
