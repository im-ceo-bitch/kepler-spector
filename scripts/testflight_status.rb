require 'base64'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

APPLE = 'api.appstoreconnect.apple.com'

def apple_token(key)
  encode = ->(bytes) { Base64.urlsafe_encode64(bytes, padding: false) }
  now = Time.now.to_i
  header = {alg: 'ES256', kid: ENV.fetch('ASC_KEY_ID'), typ: 'JWT'}
  claims = {iss: ENV.fetch('ASC_ISSUER_ID'), iat: now, exp: now + 300, aud: 'appstoreconnect-v1'}
  content = "#{encode.call(header.to_json)}.#{encode.call(claims.to_json)}"
  signature = key.dsa_sign_asn1(OpenSSL::Digest::SHA256.digest(content))
  values = OpenSSL::ASN1.decode(signature).value.map { |part| part.value.to_s(2).rjust(32, "\x00") }
  abort 'Invalid ECDSA signature' unless values.size == 2 && values.all? { |part| part.bytesize == 32 }
  "#{content}.#{encode.call(values.join)}"
end

def apple_get(path, params, key)
  uri = URI::HTTPS.build(host: APPLE, path: path, query: URI.encode_www_form(params))
  request = Net::HTTP::Get.new(uri)
  request['Authorization'] = "Bearer #{apple_token(key)}"
  result = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 12, read_timeout: 25) do |http|
    http.request(request)
  end
  return nil if %w[429 500 502 503 504].include?(result.code)
  abort "App Store Connect returned HTTP #{result.code} for #{path.split('/').last}" unless result.code == '200'
  JSON.parse(result.body)
end

key = OpenSSL::PKey.read(Base64.strict_decode64(ENV.fetch('ASC_KEY_P8_BASE64').strip))
bundle = ENV.fetch('APP_BUNDLE_ID')
number = ENV.fetch('BUILD_NUMBER')
version = ENV.fetch('APP_VERSION')
abort 'Invalid requested app version or build number' unless [number, version].all? { |value| value.match?(/\A\d+(?:\.\d+){0,2}\z/) }

apps = apple_get('/v1/apps', {'filter[bundleId]' => bundle, 'limit' => '2'}, key)
abort 'Expected one Spector App Store Connect app record' unless apps && apps.fetch('data').length == 1
app_id = apps.fetch('data').first.fetch('id')
previous = nil
35.times do
  data = apple_get('/v1/builds', {
    'filter[app]' => app_id, 'filter[version]' => number, 'include' => 'preReleaseVersion,buildBetaDetail',
    'fields[preReleaseVersions]' => 'version,platform',
    'fields[buildBetaDetails]' => 'internalBuildState',
    'fields[builds]' => 'version,processingState,expired,preReleaseVersion,buildBetaDetail',
    'limit' => '10'
  }, key)
  if data
    included = data.fetch('included', [])
    build = data.fetch('data').find do |candidate|
      related = candidate.dig('relationships', 'preReleaseVersion', 'data', 'id')
      included.any? { |row| row['id'] == related && row.dig('attributes', 'version') == version &&
                             row.dig('attributes', 'platform') == 'IOS' }
    end
    if build
      processing = build.dig('attributes', 'processingState')
      detail = build.dig('relationships', 'buildBetaDetail', 'data', 'id')
      state = included.find { |row| row['id'] == detail }&.dig('attributes', 'internalBuildState')
      abort "Apple processing ended with #{processing}" if %w[FAILED INVALID].include?(processing)
      abort 'The requested TestFlight build has expired' if build.dig('attributes', 'expired')
      if [processing, state] != previous
        puts "Spector #{version} (#{number}): processing #{processing}; internal beta #{state || 'pending'}"
        previous = [processing, state]
      end
      if processing == 'VALID' && state == 'IN_BETA_TESTING'
        puts "Internal TestFlight availability confirmed for Spector #{version} (#{number})."
        if ENV['GITHUB_STEP_SUMMARY']
          File.open(ENV.fetch('GITHUB_STEP_SUMMARY'), 'a') do |out|
            out.puts "### Internal TestFlight availability confirmed"
            out.puts "- Spector #{version} (#{number})"
            out.puts "- Apple processing VALID, internal beta IN_BETA_TESTING"
          end
        end
        exit 0
      end
      abort "Spector #{version} (#{number}) is processed but is awaiting internal tester assignment" if
        processing == 'VALID' && state == 'READY_FOR_BETA_TESTING'
    end
  end
  sleep 25
end
abort "Spector #{version} (#{number}) internal availability has not been confirmed"
