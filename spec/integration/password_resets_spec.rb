# frozen_string_literal: true

# Pins the full password-reset flow (PasswordResetsController + UserMailer#password_reset).
RSpec.describe 'Authentication: password resets' do
  let!(:user) { create(:user, name: 'forgetful', email: 'forgetful@example.com') }

  # Requests a reset and returns the token extracted from the mailed link.
  def request_reset_token(email = 'forgetful@example.com')
    post '/password_resets', params: { password_reset: { email: email } }
    mail = mail_deliveries.last
    link = mail.text_part.body.to_s[%r{http://localhost:3000/password_resets/\S+}]
    URI(link).path.split('/')[2]
  end

  describe 'GET /password_resets/new' do
    it 'renders the forgot-password form' do
      get '/password_resets/new'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Forgot password?')
    end
  end

  describe 'POST /password_resets' do
    it 'sends reset instructions to an existing email and redirects to root' do
      post '/password_resets', params: { password_reset: { email: 'forgetful@example.com' } }
      expect(response).to redirect_to('http://www.example.com/')
      expect(flash[:info]).to eq('Email sent with password reset instructions')

      user.reload
      expect(user.reset_digest).to be_present
      expect(user.reset_sent_at).to eq(IntegrationHelpers::FROZEN_NOW)
    end

    it 'matches the email case-insensitively' do
      post '/password_resets', params: { password_reset: { email: 'FORGETFUL@Example.com' } }
      expect(response).to redirect_to('http://www.example.com/')
      expect(mail_deliveries.size).to eq(1)
    end

    it 'mails a reset link carrying the token and the email' do
      token = request_reset_token
      mail = mail_deliveries.last
      expect(mail.to).to eq(['forgetful@example.com'])
      expect(mail.from).to eq(['noreply@dad.gallery'])
      expect(mail.subject).to eq('Do Art Daily - Password Reset')

      text = mail.text_part.body.to_s
      expect(text).to include('To reset your password click the link below:')
      expect(text).to include('This link will expire in two hours.')
      expect(text).to include(
        "http://localhost:3000/password_resets/#{token}/edit?email=forgetful%40example.com"
      )
      expect(mail.html_part.body.to_s).to include('Reset password')
      expect(mail.html_part.body.to_s).to include("/password_resets/#{token}/edit")
      expect(BCrypt::Password.new(user.reload.reset_digest)).to eq(token)
    end

    it 're-renders the form with an error for an unknown email' do
      post '/password_resets', params: { password_reset: { email: 'nobody@example.com' } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Email address not found')
      expect(page_text).to include('Forgot password?')
      expect(mail_deliveries).to be_empty
    end

    it 'raises when the password_reset param is missing' do
      # PINNED BUG: params[:password_reset] is nil -> NoMethodError instead of a 400 or form error.
      expect { post '/password_resets', params: {} }.to raise_error(NoMethodError)
    end
  end

  describe 'GET /password_resets/:token/edit' do
    it 'renders the reset form with a valid token and email' do
      token = request_reset_token
      get "/password_resets/#{token}/edit", params: { email: 'forgetful@example.com' }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Reset password')
      expect(response.body).to include('Update password')
      expect(response.body).to include('value="forgetful@example.com"')
    end

    it 'redirects to root for an invalid token' do
      request_reset_token
      get '/password_resets/not-the-token/edit', params: { email: 'forgetful@example.com' }
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'redirects to root for an unknown email' do
      token = request_reset_token
      get "/password_resets/#{token}/edit", params: { email: 'other@example.com' }
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'requires the email to match exactly (the lookup is not downcased)' do
      token = request_reset_token
      get "/password_resets/#{token}/edit", params: { email: 'FORGETFUL@example.com' }
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'redirects to root when no reset was ever requested' do
      get '/password_resets/anything/edit', params: { email: 'forgetful@example.com' }
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'still works just under two hours later' do
      token = request_reset_token
      travel 119.minutes
      get "/password_resets/#{token}/edit", params: { email: 'forgetful@example.com' }
      expect(response).to have_http_status(:ok)
    end

    it 'redirects to a new reset with a flash after more than two hours' do
      token = request_reset_token
      travel 2.hours + 1.minute
      get "/password_resets/#{token}/edit", params: { email: 'forgetful@example.com' }
      expect(response).to redirect_to('http://www.example.com/password_resets/new')
      expect(flash[:danger]).to eq('Password reset has expired.')
    end
  end

  describe 'PATCH /password_resets/:token' do
    let(:token) { request_reset_token }

    def submit(password, confirmation = password, email: 'forgetful@example.com')
      patch "/password_resets/#{token}",
            params: { email: email, user: { password: password, password_confirmation: confirmation } }
    end

    it 're-renders the form when the password is blank' do
      submit('')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Password can't be empty")
      expect(session[:user_id]).to be_nil
      expect(user.reload.authenticate('password')).to be_truthy
    end

    it 're-renders the form when the confirmation does not match' do
      submit('newpass123', 'different1')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Password confirmation doesn't match Password")
      expect(session[:user_id]).to be_nil
      expect(user.reload.authenticate('password')).to be_truthy
    end

    it 're-renders the form when the new password is too short' do
      submit('abc')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Password is too short (minimum is 6 characters)')
    end

    it 'updates the password, logs the user in and redirects to their profile' do
      submit('newpass123')
      expect(response).to redirect_to("http://www.example.com/users/#{user.id}")
      expect(flash[:success]).to eq('Password has been reset.')
      expect(session[:user_id]).to eq(user.id)
      user.reload
      expect(user.authenticate('newpass123')).to be_truthy
      expect(user.authenticate('password')).to be(false)
    end

    it 'makes the reset link single-use' do
      # FIXED (security): the digest used to survive a successful reset, so the same link
      # could reset the password again until it expired.
      submit('newpass123')
      expect(user.reload.reset_digest).to be_nil
      delete '/logout'
      submit('another123')
      expect(response).to redirect_to('http://www.example.com/')
      expect(user.reload.authenticate('newpass123')).to be_truthy
    end

    it 'redirects to root for an invalid token' do
      request_reset_token
      patch '/password_resets/wrong', params: { email: 'forgetful@example.com',
                                                user: { password: 'newpass123', password_confirmation: 'newpass123' } }
      expect(response).to redirect_to('http://www.example.com/')
      expect(user.reload.authenticate('password')).to be_truthy
    end

    it 'redirects to root for a wrong email' do
      submit('newpass123', email: 'someone@example.com')
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'redirects to a new reset when expired' do
      token
      travel 3.hours
      submit('newpass123')
      expect(response).to redirect_to('http://www.example.com/password_resets/new')
      expect(flash[:danger]).to eq('Password reset has expired.')
      expect(user.reload.authenticate('password')).to be_truthy
    end
  end
end
