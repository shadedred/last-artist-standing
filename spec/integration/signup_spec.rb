# frozen_string_literal: true

# Pins account registration (UsersController#new / #create).
RSpec.describe 'Authentication: signup' do
  let(:valid_params) do
    { user: { name: 'new-artist', email: 'New.Artist@Example.com',
              password: 'secret123', password_confirmation: 'secret123' } }
  end

  describe 'GET /signup' do
    it 'redirects plain HTML requests to the root url' do
      get '/signup'
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'renders the signup form as JavaScript for xhr requests' do
      get '/signup', xhr: true
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/javascript')
      expect(response.body).to include("$('#signup-form').html(")
      expect(response.body).to include('Create my account')
    end

    it 'renders the registration-closed message for xhr when DISABLE_REGISTRATION=TRUE' do
      with_env('DISABLE_REGISTRATION' => 'TRUE') do
        get '/signup', xhr: true
      end
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Registration has temporarily been closed.')
      expect(response.body).to include('Create my account')
    end

    it 'serves the JS registration_closed template even to plain HTML requests when DISABLE_REGISTRATION=TRUE' do
      # PINNED BUG: the before_action renders 'registration_closed' (JS-only template) for a plain
      # browser GET instead of the usual redirect, so the browser receives raw JavaScript.
      with_env('DISABLE_REGISTRATION' => 'TRUE') do
        get '/signup'
      end
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/javascript')
      expect(response.body).to include('Registration has temporarily been closed.')
    end

    it 'treats any other DISABLE_REGISTRATION value as open' do
      with_env('DISABLE_REGISTRATION' => 'true') do
        get '/signup', xhr: true
      end
      expect(response.body).not_to include('Registration has temporarily been closed.')
    end
  end

  describe 'POST /users (xhr)' do
    it 'creates the user, logs them in and redirects to their profile via JS' do
      expect { post '/users', params: valid_params, xhr: true }.to change(User, :count).by(1)
      user = User.order(:id).last

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/javascript')
      expect(response.body).to include("$('#login-modal').modal('hide');")
      expect(response.body).to include("window.location='/users/#{user.id}';")
      expect(session[:user_id]).to eq(user.id)
      expect(flash[:success]).to eq(
        'Welcome to Do Art Daily! Please check your inbox for your email verification link.'
      )
    end

    it 'stores the email downcased with default flags' do
      post '/users', params: valid_params, xhr: true
      user = User.find_by!(name: 'new-artist')
      expect(user.email).to eq('new.artist@example.com')
      expect(user.verified).to be(false)
      expect(user.email_verified).to be(false)
      expect(user.approved).to be(false)
      expect(user.nsfw_level).to eq(1)
      expect(user.authenticate('secret123')).to eq(user)
    end

    it 'sends a verification email containing a working verification link' do
      post '/users', params: valid_params, xhr: true
      user = User.find_by!(name: 'new-artist')

      expect(mail_deliveries.size).to eq(1)
      mail = mail_deliveries.last
      expect(mail.to).to eq(['new.artist@example.com'])
      expect(mail.from).to eq(['noreply@dad.gallery'])
      expect(mail.subject).to eq('new-artist, please verify your email address for Do Art Daily')

      text = mail.text_part.body.to_s
      expect(text).to include('To confirm your email address:')
      expect(text).to include('This link will expire in one day.')
      link = text[%r{http://localhost:3000/users/#{user.id}/email_verification/\S+}]
      expect(link).to be_present
      expect(mail.html_part.body.to_s).to include(link)
      expect(mail.html_part.body.to_s).to include('Confirm your email address')

      expect(user.email_pending_verification).to eq('new.artist@example.com')
      expect(user.email_verification_sent_at).to eq(IntegrationHelpers::FROZEN_NOW)

      # The link from the mail actually verifies the account.
      path = URI(link).path
      get path
      expect(response).to have_http_status(:ok)
      post path
      expect(response).to redirect_to('/')
      expect(user.reload.verified).to be(true)
      expect(user.email_verified).to be(true)
    end

    it 'allows mass-assigning nsfw_level on signup' do
      post '/users', params: { user: valid_params[:user].merge(nsfw_level: 3) }, xhr: true
      expect(User.find_by!(name: 'new-artist').nsfw_level).to eq(3)
    end

    it 'ignores non-permitted attributes such as is_admin' do
      post '/users', params: { user: valid_params[:user].merge(is_admin: true, verified: true) }, xhr: true
      user = User.find_by!(name: 'new-artist')
      expect(user.is_admin).to be_falsey
      expect(user.verified).to be(false)
    end

    shared_examples 'a rejected signup' do |error_text|
      it "does not create the user and re-renders the form (#{error_text})" do
        expect { post '/users', params: params, xhr: true }.not_to change(User, :count)
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("$('#signup-form').html(")
        expect(response.body).to include(error_text)
        expect(session[:user_id]).to be_nil
        expect(mail_deliveries).to be_empty
      end
    end

    context 'with a duplicate name differing only in case' do
      before { create(:user, name: 'New-Artist') }

      let(:params) { valid_params }

      it_behaves_like 'a rejected signup', 'Name has already been taken'
    end

    context 'with a duplicate email differing only in case' do
      before { create(:user, email: 'new.artist@example.com') }

      let(:params) { valid_params }

      it_behaves_like 'a rejected signup', 'Email has already been taken'
    end

    context 'with a too-short password' do
      let(:params) { { user: valid_params[:user].merge(password: 'abc', password_confirmation: 'abc') } }

      it_behaves_like 'a rejected signup', 'Password is too short (minimum is 6 characters)'
    end

    context 'with a too-long password' do
      let(:params) do
        pw = 'a' * 31
        { user: valid_params[:user].merge(password: pw, password_confirmation: pw) }
      end

      it_behaves_like 'a rejected signup', 'Password is too long (maximum is 30 characters)'
    end

    context 'with mismatched confirmation' do
      let(:params) { { user: valid_params[:user].merge(password_confirmation: 'different1') } }

      it_behaves_like 'a rejected signup', "Password confirmation doesn&#39;t match Password"
    end

    context 'with leading whitespace in the name' do
      let(:params) { { user: valid_params[:user].merge(name: ' new-artist') } }

      it_behaves_like 'a rejected signup', 'Name is invalid'
    end

    context 'with a double space inside the name' do
      let(:params) { { user: valid_params[:user].merge(name: 'new  artist') } }

      it_behaves_like 'a rejected signup', 'Name is invalid'
    end

    context 'with a blank name' do
      let(:params) { { user: valid_params[:user].merge(name: '') } }

      it_behaves_like 'a rejected signup', "Name can&#39;t be blank"
    end

    context 'with an invalid email' do
      let(:params) { { user: valid_params[:user].merge(email: 'not-an-email') } }

      it_behaves_like 'a rejected signup', 'Email is invalid'
    end

    it 'accepts a name with single inner spaces' do
      post '/users', params: { user: valid_params[:user].merge(name: 'new artist here') }, xhr: true
      expect(User.find_by(name: 'new artist here')).to be_present
    end

    it 'renders registration_closed and creates nothing when DISABLE_REGISTRATION=TRUE' do
      with_env('DISABLE_REGISTRATION' => 'TRUE') do
        expect { post '/users', params: valid_params, xhr: true }.not_to change(User, :count)
      end
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Registration has temporarily been closed.')
      expect(session[:user_id]).to be_nil
      expect(mail_deliveries).to be_empty
    end

    it 'raises when an avatar is included in the signup' do
      # PINNED BUG: ensure_verified_to_upload_avatar runs on #create where @user is nil,
      # so `nil.verified?` raises NoMethodError whenever an avatar is supplied at signup.
      expect do
        post '/users', params: { user: valid_params[:user].merge(avatar: png_upload) }, xhr: true
      end.to raise_error(NoMethodError)
      expect(User.find_by(name: 'new-artist')).to be_nil
    end

    it 'raises on avatar even when registration is closed (avatar check runs first)' do
      # PINNED BUG: same nil.verified? crash; the avatar filter is declared before ensure_registration_open.
      with_env('DISABLE_REGISTRATION' => 'TRUE') do
        expect do
          post '/users', params: { user: valid_params[:user].merge(avatar: png_upload) }, xhr: true
        end.to raise_error(NoMethodError)
      end
    end

    it 'raises when the user param is missing entirely' do
      # PINNED BUG: ensure_verified_to_upload_avatar does params[:user][:avatar] on nil -> NoMethodError
      # (before strong params could raise ParameterMissing).
      expect { post '/users', params: {}, xhr: true }.to raise_error(NoMethodError)
    end
  end

  describe 'POST /users (non-xhr)' do
    it 'creates the user but raises UnknownFormat because only JS is handled' do
      # PINNED BUG: a plain HTML signup POST saves the user, logs in and sends mail, then raises UnknownFormat.
      expect { post '/users', params: valid_params }.to raise_error(ActionController::UnknownFormat)
      expect(User.find_by(name: 'new-artist')).to be_present
      expect(mail_deliveries.size).to eq(1)
    end
  end
end
