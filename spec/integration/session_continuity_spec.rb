# frozen_string_literal: true

# Pins that sessions issued by the pre-upgrade (Rails 6.1) app keep working
# after the upgrade, so the deploy does not log every user out.
#
# The fixture cookie was minted by Rails 6.1.7.4 using the test secret_key_base
# for user id 4242 (see spec/fixtures/legacy_cookies). Production must keep its
# SECRET_KEY_BASE and cookie key/serializer/digest settings compatible.
RSpec.describe 'Session cookie continuity across the upgrade' do
  let(:legacy_cookie) do
    Rails.root.join('spec/fixtures/legacy_cookies/rails_6_1_session.txt').read.strip
  end

  let!(:user) do
    create(:user, id: 4242, name: 'legacy-cookie-user', email: 'legacy@example.com')
  end

  it 'accepts a session cookie issued by Rails 6.1' do
    get '/notifications', headers: { 'Cookie' => "_workspace_session=#{legacy_cookie}" }
    expect(response).to have_http_status(:ok)
    expect(session[:user_id]).to eq(4242)
  end

  it 'treats a tampered cookie as logged out' do
    get '/notifications', headers: { 'Cookie' => "_workspace_session=#{legacy_cookie.reverse}" }
    expect(response).to have_http_status(:forbidden)
  end

  it 'still issues the session under the _workspace_session cookie name' do
    log_in_as(user)
    expect(Array(response.headers['Set-Cookie']).join("\n")).to include('_workspace_session=')
  end
end
