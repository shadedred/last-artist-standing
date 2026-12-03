# frozen_string_literal: true

# Pins the login/logout endpoints (SessionsController) and the per-request
# UserSession bookkeeping (ApplicationController#record_user_session).
RSpec.describe 'Authentication: sessions' do
  let!(:user) { create(:user, name: 'session-user', email: 'session@example.com') }

  describe 'GET /login' do
    it 'redirects plain HTML requests to the root url' do
      get '/login'
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'renders the login form as JavaScript for xhr requests' do
      get '/login', xhr: true
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/javascript')
      expect(response.body).to include("$('#login-form').html(")
      expect(response.body).to include('Forgot Password?')
      expect(response.body).not_to include('Invalid email/password combination')
    end
  end

  describe 'POST /login (xhr)' do
    it 'logs the user in with correct credentials and reloads the page' do
      post '/login', params: { session: { email: 'session@example.com', password: 'password' } }, xhr: true
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/javascript')
      expect(session[:user_id]).to eq(user.id)
      expect(response.body).to include("$('#login-modal').modal('hide');")
      expect(response.body).to include('window.location.reload()')
    end

    it 'downcases the submitted email before lookup' do
      post '/login', params: { session: { email: 'SESSION@Example.COM', password: 'password' } }, xhr: true
      expect(session[:user_id]).to eq(user.id)
    end

    it 'does not log in with the wrong password and re-renders the form with an error' do
      post '/login', params: { session: { email: 'session@example.com', password: 'wrong!!' } }, xhr: true
      expect(response).to have_http_status(:ok)
      expect(session[:user_id]).to be_nil
      expect(response.body).to include('Invalid email/password combination')
      expect(response.body).to include("$('#login-form').html(")
    end

    it 'does not log in an unknown email' do
      post '/login', params: { session: { email: 'nobody@example.com', password: 'password' } }, xhr: true
      expect(response).to have_http_status(:ok)
      expect(session[:user_id]).to be_nil
      expect(response.body).to include('Invalid email/password combination')
    end

    it 'does not set the x_auth cookie when X_AUTH_SECRET is not configured' do
      with_env('X_AUTH_SECRET' => nil) do
        log_in_as(user)
      end
      expect(Array(response.headers['Set-Cookie']).join("\n")).not_to include('x_auth=')
      expect(user.reload.x_site_auth_digest).to be_nil
    end

    it 'raises when the session params are missing' do
      # PINNED BUG: params[:session] is nil, so `nil[:email]` raises NoMethodError instead of a 400/form.
      expect { post '/login', params: {}, xhr: true }.to raise_error(NoMethodError)
    end
  end

  describe 'POST /login (non-xhr)' do
    it 'raises UnknownFormat because only the JS format is handled' do
      # PINNED BUG: a plain HTML form POST to /login is not handled at all (respond_to only has format.js).
      expect do
        post '/login', params: { session: { email: 'session@example.com', password: 'password' } }
      end.to raise_error(ActionController::UnknownFormat)
    end

    it 'raises UnknownFormat for bad credentials as well' do
      expect do
        post '/login', params: { session: { email: 'session@example.com', password: 'nope' } }
      end.to raise_error(ActionController::UnknownFormat)
    end
  end

  describe 'DELETE /logout' do
    it 'logs out a logged-in user and redirects to root' do
      log_in_as(user)
      delete '/logout'
      expect(response).to redirect_to('http://www.example.com/')
      expect(session[:user_id]).to be_nil
      # The x_auth cookie is always expired on logout, scoped to /x_site_auth/.
      expect(Array(response.headers['Set-Cookie']).join("\n"))
        .to include('x_auth=""; Secure; SameSite=None; Path=/x_site_auth/; Max-Age=-1')
    end

    it 'leaves subsequent requests logged out' do
      log_in_as(user)
      delete '/logout'
      get '/notifications'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
    end

    it 'clears the stored x-site auth digest' do
      user.update_retain_password(x_site_auth_digest: User.digest('abc'))
      log_in_as(user)
      delete '/logout'
      expect(user.reload.x_site_auth_digest).to be_nil
    end

    it 'raises when nobody is logged in' do
      # PINNED BUG: log_out calls current_user.clear_x_site_auth_code with current_user == nil.
      expect { delete '/logout' }.to raise_error(NoMethodError)
    end
  end

  describe 'record_user_session' do
    it 'records nothing for anonymous visitors' do
      expect { get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' } }.not_to change(UserSession, :count)
    end

    it 'creates a UserSession for the IP on the first logged-in request' do
      # The login request itself happens before current_user is set, so it records nothing.
      expect { log_in_as(user) }.not_to change(UserSession, :count)

      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' }
      sessions = UserSession.where(user_id: user.id)
      expect(sessions.count).to eq(1)
      expect(sessions.first.ip_address).to eq('10.0.0.1')
    end

    it 'touches the latest session instead of creating a new one for the same IP' do
      log_in_as(user)
      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' }
      first = UserSession.find_by!(user_id: user.id)

      travel 1.hour
      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' }
      expect(UserSession.where(user_id: user.id).count).to eq(1)
      expect(first.reload.updated_at).to be_within(1.second).of(IntegrationHelpers::FROZEN_NOW + 1.hour)
    end

    it 'creates a new session row when the IP changes, and again when switching back' do
      log_in_as(user)
      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' }
      travel 1.minute
      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.2' }
      travel 1.minute
      get '/', headers: { 'REMOTE_ADDR' => '10.0.0.1' }

      ips = UserSession.where(user_id: user.id).order(:created_at).pluck(:ip_address)
      expect(ips).to eq(%w[10.0.0.1 10.0.0.2 10.0.0.1])
    end

    it 'also records the session on the logout request itself' do
      log_in_as(user)
      delete '/logout', headers: { 'REMOTE_ADDR' => '10.9.9.9' }
      expect(UserSession.where(user_id: user.id).pluck(:ip_address)).to eq(['10.9.9.9'])
    end
  end
end
