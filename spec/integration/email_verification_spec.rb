# frozen_string_literal: true

# Pins EmailVerificationsController: requesting, throttling, and consuming verification links.
RSpec.describe 'Authentication: email verification' do
  let!(:user) do
    create(:user, name: 'unverified-user', email: 'unverified@example.com',
                  verified: false, email_verified: false)
  end
  let(:other) { create(:user, name: 'someone-else') }

  def verification_link_path
    text = mail_deliveries.last.text_part.body.to_s
    URI(text[%r{http://localhost:3000/users/\d+/email_verification/\S+}]).path
  end

  # Sends a verification mail through the real endpoint and returns the link path.
  def request_verification
    post "/users/#{user.id}/email_verification"
    verification_link_path
  end

  describe 'GET /users/:id/email_verification (new)' do
    it 'requires login' do
      get "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
    end

    it 'rejects a different logged-in user' do
      log_in_as(other)
      get "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
    end

    it 'renders the send-verification page for the owner' do
      log_in_as(user)
      get "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Send a new verification email')
      expect(response.body).to include('Send a verification email to unverified@example.com')
    end

    it 'redirects an already-verified user to root' do
      user.update_retain_password(email_verified: true)
      log_in_as(user)
      get "/users/#{user.id}/email_verification"
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('You already verified your email address!')
    end

    it 'treats a user who is verified (account) but not email_verified as still needing verification' do
      user.update_retain_password(verified: true, email_verified: false)
      log_in_as(user)
      get "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:ok)
    end

    it 'renders 404 for an unknown user id' do
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      get '/users/999999/email_verification'
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end

  describe 'POST /users/:id/email_verification (create)' do
    it 'requires login' do
      post "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:forbidden)
      expect(mail_deliveries).to be_empty
    end

    it 'rejects a different logged-in user' do
      log_in_as(other)
      post "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:forbidden)
      expect(mail_deliveries).to be_empty
    end

    it 'sends a verification email and redirects to root' do
      log_in_as(user)
      post "/users/#{user.id}/email_verification"
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('An email verification link has been sent to unverified@example.com.')

      expect(mail_deliveries.size).to eq(1)
      mail = mail_deliveries.last
      expect(mail.to).to eq(['unverified@example.com'])
      expect(mail.subject).to eq('unverified-user, please verify your email address for Do Art Daily')
      expect(verification_link_path).to match(%r{\A/users/#{user.id}/email_verification/[\w-]+\z})

      user.reload
      expect(user.email_pending_verification).to eq('unverified@example.com')
      expect(user.email_verification_digest).to be_present
      expect(user.email_verification_sent_at).to eq(IntegrationHelpers::FROZEN_NOW)
    end

    it 'uses the display name in the subject when present' do
      user.update_retain_password(display_name: 'Fancy Name')
      log_in_as(user)
      post "/users/#{user.id}/email_verification"
      expect(mail_deliveries.last.subject).to eq('Fancy Name, please verify your email address for Do Art Daily')
    end

    it 'throttles a second request within 5 minutes with a 400 and the form' do
      log_in_as(user)
      post "/users/#{user.id}/email_verification"
      travel 4.minutes
      post "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:bad_request)
      expect(page_text).to include('Send a new verification email')
      expect(flash[:danger]).to eq(
        'You already sent an email confirmation too recently! Please re-check your inbox or wait a few minutes and try again.'
      )
      expect(mail_deliveries.size).to eq(1)
    end

    it 'still throttles at exactly 5 minutes' do
      log_in_as(user)
      post "/users/#{user.id}/email_verification"
      travel 5.minutes
      post "/users/#{user.id}/email_verification"
      expect(response).to have_http_status(:bad_request)
    end

    it 'allows a new request after more than 5 minutes and invalidates the old link' do
      log_in_as(user)
      old_path = request_verification
      travel 5.minutes + 1.second
      new_path = request_verification
      expect(response).to redirect_to('/')
      expect(mail_deliveries.size).to eq(2)
      expect(new_path).not_to eq(old_path)

      get old_path
      expect(response).to redirect_to("/users/#{user.id}/edit")
    end

    it 'redirects an already-verified user without sending mail' do
      user.update_retain_password(email_verified: true)
      log_in_as(user)
      post "/users/#{user.id}/email_verification"
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('You already verified your email address!')
      expect(mail_deliveries).to be_empty
    end

    it 'renders 404 for an unknown user id' do
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      post '/users/999999/email_verification'
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end

  describe 'GET /users/:id/email_verification/:token (edit)' do
    it 'requires login' do
      log_in_as(user)
      path = request_verification
      delete '/logout'
      get path
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
    end

    it 'rejects a different logged-in user' do
      log_in_as(user)
      path = request_verification
      delete '/logout'
      log_in_as(other)
      get path
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
    end

    it 'renders the confirmation page with a valid token' do
      log_in_as(user)
      get request_verification
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Confirm your email address')
      expect(response.body).to include('Confirm unverified-user is my DAD account')
    end

    it 'redirects to the edit page when no verification was requested' do
      log_in_as(user)
      get "/users/#{user.id}/email_verification/sometoken"
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(flash[:danger]).to eq('You have not requested an email verification link! Try sending a new one.')
    end

    it 'redirects to the edit page with a wrong token' do
      log_in_as(user)
      request_verification
      get "/users/#{user.id}/email_verification/wrong-token"
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(flash[:danger]).to eq('That is not the correct email verification link! Try sending a new one.')
    end

    it 'is still active just under one day later' do
      log_in_as(user)
      path = request_verification
      travel 1.day - 1.minute
      get path
      expect(response).to have_http_status(:ok)
    end

    it 'redirects to the edit page once expired (more than one day)' do
      log_in_as(user)
      path = request_verification
      travel 1.day + 1.minute
      get path
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(flash[:danger]).to eq("Your email verification link has expired! You'll need to send a new one.")
    end

    it 'redirects an already-verified user to root' do
      log_in_as(user)
      path = request_verification
      user.update_retain_password(email_verified: true)
      get path
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('You already verified your email address!')
    end

    it 'renders 404 for an unknown user id' do
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      get '/users/999999/email_verification/tok'
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end

  describe 'POST /users/:id/email_verification/:token (update)' do
    it 'verifies the account and email and redirects to root' do
      log_in_as(user)
      path = request_verification
      post path
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('Your email address has been verified!')
      user.reload
      expect(user.verified).to be(true)
      expect(user.email_verified).to be(true)
    end

    it 'does not clear the pending verification data after verifying' do
      log_in_as(user)
      post request_verification
      user.reload
      expect(user.email_pending_verification).to eq('unverified@example.com')
      expect(user.email_verification_digest).to be_present
    end

    it 'redirects to root on a second use of the link (already verified)' do
      log_in_as(user)
      path = request_verification
      post path
      post path
      expect(response).to redirect_to('/')
      expect(flash[:success]).to eq('You already verified your email address!')
    end

    it 'does not verify with a wrong token' do
      log_in_as(user)
      request_verification
      post "/users/#{user.id}/email_verification/wrong-token"
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(user.reload.email_verified).to be(false)
      expect(user.verified).to be(false)
    end

    it 'does not verify an expired link' do
      log_in_as(user)
      path = request_verification
      travel 2.days
      post path
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(flash[:danger]).to eq("Your email verification link has expired! You'll need to send a new one.")
      expect(user.reload.email_verified).to be(false)
    end

    it 'does not verify without a pending request' do
      log_in_as(user)
      post "/users/#{user.id}/email_verification/whatever"
      expect(response).to redirect_to("/users/#{user.id}/edit")
      expect(user.reload.email_verified).to be(false)
    end

    it 'requires login' do
      log_in_as(user)
      path = request_verification
      delete '/logout'
      post path
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.email_verified).to be(false)
    end

    it 'rejects a different logged-in user' do
      log_in_as(user)
      path = request_verification
      delete '/logout'
      log_in_as(other)
      post path
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.email_verified).to be(false)
    end

    it 'renders 404 for an unknown user id' do
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      post '/users/999999/email_verification/tok'
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end
  end
end
