# frozen_string_literal: true

require 'jwt'

# Pins the cross-site authentication API (XSiteAuthController, docs/api/cross-site-authentication.md)
# and the x_auth cookie handling in SessionsHelper.
#
# The x_site_auth routes are only drawn when ENV['X_AUTH_HOST'] is set at route-draw time, so the
# routes are reloaded around each example with the env in place, then reloaded again afterwards.
RSpec.describe 'Authentication: cross-site auth' do
  def with_x_auth_routes(vars, example)
    with_env(vars) do
      Rails.application.reload_routes!
      example.run
    end
  ensure
    Rails.application.reload_routes!
  end

  # All Set-Cookie lines (Rack 2 joins them with "\n"; Rack 3 may use an Array).
  def set_cookie_lines
    Array(response.headers['Set-Cookie']).flat_map { |l| l.split("\n") }
  end

  # The value of the (non-expiring) x_auth cookie set by the last response.
  def issued_x_auth_value
    line = set_cookie_lines.find { |l| l.start_with?('x_auth=') && !l.include?('Max-Age=-1') }
    line && line[/\Ax_auth=([^;]*)/, 1]
  end

  def with_cookie(value)
    { 'Cookie' => "x_auth=#{value}" }
  end

  let!(:user) { create(:user, name: 'xauth-user', email: 'xauth@example.com') }

  context 'when X_AUTH_HOST is not configured' do
    around { |ex| with_x_auth_routes({ 'X_AUTH_HOST' => nil, 'X_AUTH_SECRET' => nil }, ex) }

    it 'does not route /x_site_auth/login' do
      expect { get '/x_site_auth/login' }.to raise_error(ActionController::RoutingError)
    end

    it 'does not route /x_site_auth/sign' do
      expect { post '/x_site_auth/sign' }.to raise_error(ActionController::RoutingError)
    end

    it 'does not route /x_site_auth/auto_login_available' do
      expect { get '/x_site_auth/auto_login_available' }.to raise_error(ActionController::RoutingError)
    end
  end

  context 'when X_AUTH_HOST is a full URL rather than a bare host' do
    around do |ex|
      with_x_auth_routes({ 'X_AUTH_HOST' => 'https://other.example', 'X_AUTH_SECRET' => 's3cret' }, ex)
    end

    it 'rejects every return_to because URI#host never equals the configured value' do
      # The docs say X_AUTH_HOST must be a bare domain (e.g. example.com); a URL here disables login.
      get '/x_site_auth/login', params: { return_to: 'https://other.example/page' }
      expect(response).to have_http_status(:forbidden)
      expect(flash[:danger]).to eq("You can't use your DAD account to log in to other.example!")
    end
  end

  context 'when configured' do
    around do |ex|
      with_x_auth_routes({ 'X_AUTH_HOST' => 'other.example', 'X_AUTH_SECRET' => 's3cret' }, ex)
    end

    describe 'x_auth cookie on login/logout' do
      it 'sets a Secure SameSite=None x_auth cookie scoped to /x_site_auth/ on login' do
        log_in_as(user)
        line = set_cookie_lines.find { |l| l.start_with?('x_auth=') }
        expect(line).to match(%r{\Ax_auth=#{user.id}/[\w-]+; Secure; SameSite=None; Path=/x_site_auth/\z})
        code = issued_x_auth_value.split('/').last
        expect(user.reload.x_site_auth_code_correct?(code)).to be(true)
      end

      it 'does not set the cookie on a failed login' do
        post '/login', params: { session: { email: 'xauth@example.com', password: 'wrong' } }, xhr: true
        expect(issued_x_auth_value).to be_nil
        expect(user.reload.x_site_auth_digest).to be_nil
      end

      it 'sets the cookie on signup as well' do
        post '/users', params: { user: { name: 'xauth-new', email: 'xnew@example.com',
                                         password: 'secret123', password_confirmation: 'secret123' } }, xhr: true
        new_user = User.find_by!(name: 'xauth-new')
        expect(issued_x_auth_value).to start_with("#{new_user.id}/")
      end

      it 'expires the cookie and clears the digest on logout' do
        log_in_as(user)
        delete '/logout'
        expect(set_cookie_lines).to include('x_auth=""; Secure; SameSite=None; Path=/x_site_auth/; Max-Age=-1')
        expect(user.reload.x_site_auth_digest).to be_nil
      end

      it 'rotates the code on every login' do
        log_in_as(user)
        first = issued_x_auth_value
        log_in_as(user)
        second = issued_x_auth_value
        expect(second).not_to eq(first)
        expect(user.reload.x_site_auth_code_correct?(first.split('/').last)).to be(false)
      end
    end

    describe 'GET /x_site_auth/auto_login_available' do
      it 'returns "false" with no cookie' do
        get '/x_site_auth/auto_login_available'
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq('text/plain')
        expect(response.body).to eq('false')
        expect(response.headers['Pragma']).to eq('no-cache')
        expect(response.headers['Expires']).to eq('Fri, 01 Jan 1990 00:00:00 GMT')
        expect(response.headers['Cache-Control']).to include('no-store')
      end

      it 'returns "true" with a valid cookie' do
        log_in_as(user)
        value = issued_x_auth_value
        get '/x_site_auth/auto_login_available', headers: with_cookie(value)
        expect(response.body).to eq('true')
      end

      it 'returns "false" for a wrong code' do
        log_in_as(user)
        get '/x_site_auth/auto_login_available', headers: with_cookie("#{user.id}/nope")
        expect(response.body).to eq('false')
      end

      it 'returns "false" for an unknown user' do
        get '/x_site_auth/auto_login_available', headers: with_cookie('999999/abc')
        expect(response.body).to eq('false')
      end

      it 'returns "false" for a malformed cookie' do
        get '/x_site_auth/auto_login_available', headers: with_cookie('garbage')
        expect(response.body).to eq('false')
      end

      it 'returns "false" after logout' do
        log_in_as(user)
        value = issued_x_auth_value
        delete '/logout'
        get '/x_site_auth/auto_login_available', headers: with_cookie(value)
        expect(response.body).to eq('false')
      end
    end

    describe 'GET /x_site_auth/login' do
      it 'is unauthorized without return_to' do
        get '/x_site_auth/login'
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include("Las-tan says you're not allowed to do that!")
        expect(flash[:danger]).to eq("You didn't specify which page to return to!")
      end

      it 'is unauthorized for a non-https return_to' do
        get '/x_site_auth/login', params: { return_to: 'http://other.example/page' }
        expect(response).to have_http_status(:forbidden)
        expect(flash[:danger]).to eq(
          'HTTPS is required for cross-site authentication; http://other.example/page is not an HTTPS URL.'
        )
      end

      it 'is unauthorized for a relative return_to' do
        get '/x_site_auth/login', params: { return_to: '/page' }
        expect(response).to have_http_status(:forbidden)
        expect(flash[:danger]).to eq('HTTPS is required for cross-site authentication; /page is not an HTTPS URL.')
      end

      it 'is unauthorized for a different host' do
        get '/x_site_auth/login', params: { return_to: 'https://evil.example/page' }
        expect(response).to have_http_status(:forbidden)
        expect(flash[:danger]).to eq("You can't use your DAD account to log in to evil.example!")
      end

      it 'is unauthorized for a subdomain of the configured host' do
        get '/x_site_auth/login', params: { return_to: 'https://sub.other.example/page' }
        expect(response).to have_http_status(:forbidden)
      end

      it 'is unauthorized for an https URL without a host' do
        get '/x_site_auth/login', params: { return_to: 'https:page' }
        expect(response).to have_http_status(:forbidden)
        expect(flash[:danger]).to eq("You can't use your DAD account to log in to no website at all!")
      end

      it 'raises for an unparseable return_to' do
        # PINNED BUG: URI() is called on raw user input, so a malformed URL raises InvalidURIError (500).
        expect { get '/x_site_auth/login', params: { return_to: 'https://bad host/' } }
          .to raise_error(URI::InvalidURIError)
      end

      it 'renders a login/register page when logged out' do
        get '/x_site_auth/login', params: { return_to: 'https://other.example/page?x=1' }
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Log in to other.example')
        expect(page_text).to include('After you log in, you will be returned to https://other.example/page?x=1')
        expect(response.body).to include('Create my account')
        expect(response.headers['Pragma']).to eq('no-cache')
      end

      it 'resets the cookie and redirects with 303 when logged in' do
        log_in_as(user)
        old_value = issued_x_auth_value
        get '/x_site_auth/login', params: { return_to: 'https://other.example/page?x=1' }
        expect(response).to have_http_status(:see_other)
        expect(response.location).to eq('https://other.example/page?x=1')
        new_value = issued_x_auth_value
        expect(new_value).to start_with("#{user.id}/")
        expect(new_value).not_to eq(old_value)
        expect(user.reload.x_site_auth_code_correct?(new_value.split('/').last)).to be(true)
      end
    end

    describe 'POST /x_site_auth/sign' do
      it 'returns 422 without a code' do
        post '/x_site_auth/sign'
        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to eq('You need to submit a code to sign!')
      end

      it 'returns 401 without a cookie' do
        post '/x_site_auth/sign', params: { code: 'abc' }
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('You do not have an x-auth cookie set.')
      end

      it 'returns 401 for a malformed cookie' do
        post '/x_site_auth/sign', params: { code: 'abc' }, headers: with_cookie('no-slash-here')
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('You do not have an x-auth cookie set.')
      end

      it 'returns 401 for an unknown user' do
        post '/x_site_auth/sign', params: { code: 'abc' }, headers: with_cookie('999999/whatever')
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('That user does not exist!')
      end

      it 'returns 401 for a wrong code' do
        log_in_as(user)
        post '/x_site_auth/sign', params: { code: 'abc' }, headers: with_cookie("#{user.id}/wrong")
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('Your x-site auth code is incorrect.')
      end

      it 'returns 401 for a user who never logged in (no digest)' do
        post '/x_site_auth/sign', params: { code: 'abc' }, headers: with_cookie("#{user.id}/anything")
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('Your x-site auth code is incorrect.')
      end

      it 'returns 401 with an old cookie after logout' do
        log_in_as(user)
        value = issued_x_auth_value
        delete '/logout'
        post '/x_site_auth/sign', params: { code: 'abc' }, headers: with_cookie(value)
        expect(response).to have_http_status(:unauthorized)
        expect(response.body).to eq('Your x-site auth code is incorrect.')
      end

      it 'returns an HS256 JWT with code, user id and a 30 second expiry' do
        log_in_as(user)
        value = issued_x_auth_value
        post '/x_site_auth/sign', params: { code: 'nonce-123' }, headers: with_cookie(value)
        expect(response).to have_http_status(:ok)
        expect(response.media_type).to eq('text/plain')

        payload, header = JWT.decode(response.body, 's3cret', true, algorithm: 'HS256')
        expect(header['alg']).to eq('HS256')
        # NB: the docs say "user_id" and an ISO-8601 "exp"; the actual payload uses "user" and epoch seconds.
        expect(payload).to eq(
          'code' => 'nonce-123',
          'user' => user.id,
          'exp' => (IntegrationHelpers::FROZEN_NOW + 30.seconds).to_i
        )
      end

      it 'does not need the DAD session cookie, only the x_auth cookie' do
        log_in_as(user)
        value = issued_x_auth_value
        # The explicit Cookie header replaces the session cookie entirely.
        post '/x_site_auth/sign', params: { code: 'c' }, headers: with_cookie(value)
        expect(response).to have_http_status(:ok)
        expect(JWT.decode(response.body, 's3cret', true, algorithm: 'HS256').first['user']).to eq(user.id)
      end

      it 'produces a token that fails verification with a different secret' do
        log_in_as(user)
        post '/x_site_auth/sign', params: { code: 'c' }, headers: with_cookie(issued_x_auth_value)
        expect { JWT.decode(response.body, 'other', true, algorithm: 'HS256') }
          .to raise_error(JWT::VerificationError)
      end
    end
  end
end
