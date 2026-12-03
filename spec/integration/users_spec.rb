# frozen_string_literal: true

# Pins UsersController: listing, profiles, account settings, deletion, and per-user submissions.
RSpec.describe 'Accounts: users' do
  let!(:user) { create(:user, name: 'profile-owner', email: 'owner@example.com', approved: true) }
  let(:other) { create(:user, name: 'other-person', approved: true) }

  def users_path_for(u)
    "http://www.example.com/users/#{u.id}"
  end

  # Index position of each name in the response body.
  def body_positions(*names)
    names.map { |n| response.body.index(">#{n}<") || response.body.index(n) }
  end

  describe 'GET /find and /users (index)' do
    it 'renders the user list at /find' do
      get '/find'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('User List')
      expect(page_text).to include('profile-owner')
    end

    it 'renders the same list at /users' do
      get '/users'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('User List')
      expect(page_text).to include('profile-owner')
    end

    it 'orders by current_streak desc, then id desc' do
      low = create(:user, name: 'streak-low', current_streak: 1)
      high = create(:user, name: 'streak-high', current_streak: 10)
      tie_a = create(:user, name: 'streak-tie-a', current_streak: 5)
      tie_b = create(:user, name: 'streak-tie-b', current_streak: 5)
      get '/users'
      positions = body_positions(high.name, tie_b.name, tie_a.name, low.name, user.name)
      expect(positions).to all(be_present)
      expect(positions).to eq(positions.sort)
    end

    it 'filters by searchname against name, case-insensitively' do
      create(:user, name: 'Picasso-Fan')
      get '/users', params: { searchname: 'picasso' }
      expect(page_text).to include('Picasso-Fan')
      expect(page_text).not_to include('profile-owner')
    end

    it 'filters by searchname against display_name too' do
      create(:user, name: 'plainname', display_name: 'Monet Lover')
      get '/find', params: { searchname: 'MONET' }
      expect(page_text).to include('Monet Lover')
      expect(page_text).not_to include('profile-owner')
    end

    it 'shows everyone when searchname is blank' do
      other
      get '/users', params: { searchname: '' }
      expect(page_text).to include('profile-owner')
      expect(page_text).to include('other-person')
    end

    it 'treats SQL LIKE wildcards in searchname literally as wildcards' do
      create(:user, name: 'abc-def')
      get '/users', params: { searchname: 'abc%def' }
      expect(page_text).to include('abc-def')
    end

    it 'paginates 25 users per page' do
      User.delete_all
      users = Array.new(26) { |i| create(:user, name: format('pager-%02d', i)) }
      get '/users'
      expect(page_text).to include('Displaying User 1 - 25 of 26 in total')
      # Same streak, so id desc: the first-created user is pushed to page 2.
      expect(page_text).not_to include('pager-00')
      expect(page_text).to include('pager-25')
      expect(response.body).to include('page=2')

      get '/users', params: { page: 2 }
      expect(page_text).to include('Displaying User 26 - 26 of 26 in total')
      expect(page_text).to include(users.first.name)
      expect(page_text).not_to include('pager-25')
    end

    it 'shows no pagination links with 25 or fewer users' do
      get '/users'
      expect(response.body).not_to include('page=2')
    end
  end

  describe 'GET /users/:id (show)' do
    it 'is public and shows the username, join date and empty sections' do
      get "/users/#{user.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('profile-owner')
      expect(page_text).to include('Joined July 15, 2022')
      expect(page_text).to include('Badges Awarded')
      expect(page_text).to include('No badges awarded yet!')
      expect(page_text).to include('Latest Submissions')
      expect(page_text).not_to include('Edit Profile')
    end

    it 'uses the display name when set' do
      user.update_retain_password(display_name: 'The Owner')
      get "/users/#{user.id}"
      expect(page_text).to include('The Owner')
      expect(response.body).to include('<title>')
    end

    it 'includes open-graph tags for approved, unbanned users' do
      get "/users/#{user.id}"
      expect(response.body).to include('property="og:title"')
      expect(response.body).to include('Do Art Daily! profile-owner')
    end

    it 'omits the profile open-graph tags for unapproved users (site defaults remain)' do
      user.update_retain_password(approved: false)
      get "/users/#{user.id}"
      expect(response.body).not_to include('Do Art Daily! profile-owner')
      expect(response.body).to include('Do Art Daily! A habit tracker for artists.')
    end

    it 'shows the Edit Profile button to the owner' do
      log_in_as(user)
      get "/users/#{user.id}"
      expect(page_text).to include('Edit Profile')
      expect(response.body).to include("/users/#{user.id}/edit")
    end

    it 'shows a Follow button to other logged-in users' do
      log_in_as(other)
      get "/users/#{user.id}"
      expect(response.body).to include("/follow/#{user.id}")
      expect(page_text).not_to include('Edit Profile')
    end

    it 'shows an Unfollow button when already following' do
      create(:follower, user: other, following: user)
      log_in_as(other)
      get "/users/#{user.id}"
      expect(response.body).to include("/unfollow/#{user.id}")
    end

    context 'when unapproved' do
      before { user.update_retain_password(approved: false) }

      it 'shows the owner the unapproved notice and explanation' do
        log_in_as(user)
        get "/users/#{user.id}"
        expect(page_text).to include('Unapproved Account')
        expect(page_text).to include('Your submissions will be subject to review by moderators')
      end

      it 'shows moderators the unapproved badge without the explanation' do
        log_in_as(moderator_user)
        get "/users/#{user.id}"
        expect(page_text).to include('Unapproved Account')
        expect(page_text).not_to include('Your submissions will be subject to review by moderators')
        expect(page_text).to include('Approve User')
      end

      it 'hides the notice from the public' do
        get "/users/#{user.id}"
        expect(page_text).not_to include('Unapproved Account')
      end
    end

    context 'with bans' do
      before do
        create(:site_ban, user: user, expiration: Date.new(2022, 7, 25), reason: 'being rude')
        create(:site_ban, user: user, expiration: Date.new(2022, 1, 1), reason: 'old offence',
                          created_at: Time.utc(2021, 12, 25))
      end

      it 'shows the active ban to everyone' do
        get "/users/#{user.id}"
        expect(page_text).to include('Banned until Jul 25')
        expect(page_text).to include('Ban Reason: being rude')
        expect(page_text).not_to include('Ban History')
        expect(response.body).not_to include('Do Art Daily! profile-owner')
      end

      it 'shows the full ban history to moderators' do
        log_in_as(moderator_user)
        get "/users/#{user.id}"
        expect(page_text).to include('Ban History')
        expect(page_text).to include('old offence')
        expect(page_text).to include('being rude')
        expect(page_text).to include('Dec 25, 2021')
        expect(page_text).to include('Lift Ban')
      end

      it 'does not show an expired ban as active' do
        SiteBan.find_by!(reason: 'being rude').update!(expiration: Date.new(2022, 7, 1))
        get "/users/#{user.id}"
        expect(page_text).not_to include('Banned until')
      end
    end

    it 'shows the marked-for-death notice to moderators' do
      create(:site_ban, user: user, expiration: Date.new(2300, 1, 1), reason: 'spam bot')
      user.update_retain_password(marked_for_death: true)
      log_in_as(moderator_user)
      get "/users/#{user.id}"
      expect(page_text).to include('Marked For Death')
      expect(page_text).to include('Reason: spam bot')
      expect(page_text).not_to include('Mark For Death')
    end

    it 'shows awarded badges except badge id 1, highest prestige first' do
      map = BadgeMap.where.not(badge_id: 1).order(:id).first
      create(:award, user: user, badge: map.badge, prestige: map.prestige)
      create(:award, user: user, badge: Badge.find(1), prestige: 1)
      get "/users/#{user.id}"
      expect(page_text).not_to include('No badges awarded yet!')
      expect(response.body).to include(map.badge.name)
      expect(response.body).to include("/challenges/#{map.badge.challenge_id}")
      expect(response.body).not_to include("/challenges/#{Badge.find(1).challenge_id}\"")
    end

    it 'links the latest approved submissions' do
      sub = create(:submission, user: user, title: 'My Piece')
      get "/users/#{user.id}"
      expect(response.body).to include("/submissions/#{sub.id}")
      expect(response.body).to include('alt="My Piece"')
    end

    it 'hides unapproved submissions from the public but shows them to the owner' do
      sub = create(:submission, user: user, approved: false)
      get "/users/#{user.id}"
      expect(response.body).not_to include("/submissions/#{sub.id}\"")

      log_in_as(user)
      get "/users/#{user.id}"
      expect(response.body).to include("/submissions/#{sub.id}")
    end

    it 'raises RecordNotFound for an unknown id' do
      expect { get '/users/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'GET /users/:id/edit' do
    it 'requires login' do
      get "/users/#{user.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
    end

    it 'rejects other users' do
      log_in_as(other)
      get "/users/#{user.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
    end

    it 'renders the settings page for the owner' do
      log_in_as(user)
      get "/users/#{user.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('User Credentials')
      expect(page_text).to include('Enter your old password to confirm changes.')
      expect(page_text).to include("You aren't following anyone")
      expect(page_text).to include('Nuke My Account')
      # Factory users are verified but not email_verified.
      expect(page_text).to include('Your email address has not yet been verified.')
      expect(page_text).to include('Click here to verify your email address.')
    end

    it 'tells unverified users they must verify before uploading an avatar' do
      user.update_retain_password(verified: false)
      log_in_as(user)
      get "/users/#{user.id}/edit"
      expect(page_text).to include('Your account has not yet been verified.')
      expect(page_text).to include('You must verify your email address to upload an avatar.')
    end

    it 'offers to re-send when a verification is pending' do
      user.send_email_verification
      log_in_as(user)
      get "/users/#{user.id}/edit"
      expect(page_text).to include('re-send your verification email.')
    end

    it 'lists followed users' do
      followed = create(:user, name: 'followed-artist')
      create(:follower, user: user, following: followed)
      log_in_as(user)
      get "/users/#{user.id}/edit"
      expect(page_text).to include('followed-artist')
      expect(response.body).to include("/unfollow/#{followed.id}")
      expect(page_text).not_to include("You aren't following anyone")
    end

    it 'shows the banned page to a banned owner' do
      create(:site_ban, user: user, expiration: Date.new(2022, 8, 1), reason: 'timeout')
      log_in_as(user)
      get "/users/#{user.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Your ban will expire on Aug 1.')
      expect(page_text).to include('Reason: timeout')
    end
  end

  describe 'PATCH /users/:id (update)' do
    def update_user(attrs, oldpassword = 'password')
      patch "/users/#{user.id}", params: { oldpassword: oldpassword, user: attrs }
    end

    it 'requires login' do
      update_user(name: 'hacked')
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.name).to eq('profile-owner')
    end

    it 'rejects other users' do
      log_in_as(other)
      update_user(name: 'hacked')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
      expect(user.reload.name).to eq('profile-owner')
    end

    it 'rejects a banned owner' do
      create(:site_ban, user: user, expiration: Date.new(2022, 8, 1))
      log_in_as(user)
      update_user(name: 'new-name')
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.name).to eq('profile-owner')
    end

    it 're-renders the form with an error on a wrong old password' do
      # FIXED BUG (upgrade): `@user.errors[:oldpassword][0] = ...` raised FrozenError (500) on
      # Rails 6.1 and is a silent no-op on Rails 8; it now uses errors.add.
      log_in_as(user)
      update_user({ name: 'new-name' }, 'wrong')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Invalid password.')
      expect(user.reload.name).to eq('profile-owner')
    end

    it 're-renders the form with an error on a missing old password too' do
      # FIXED BUG (upgrade): `@user.errors[:oldpassword][0] = ...` raised FrozenError (500) on
      # Rails 6.1 and is a silent no-op on Rails 8; it now uses errors.add.
      log_in_as(user)
      patch "/users/#{user.id}", params: { user: { name: 'x-y' } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Invalid password.')
      expect(user.reload.name).to eq('profile-owner')
    end

    it 'raises when the user param is missing' do
      # PINNED BUG: ensure_verified_to_upload_avatar does params[:user][:avatar] on nil -> NoMethodError.
      log_in_as(user)
      expect { patch "/users/#{user.id}", params: { oldpassword: 'password' } }.to raise_error(NoMethodError)
    end

    it 'changes the name and keeps the old password when password fields are blank' do
      log_in_as(user)
      update_user(name: 'renamed-owner', password: '', password_confirmation: '')
      expect(response).to redirect_to(users_path_for(user))
      expect(flash[:success]).to eq('Profile updated.')
      user.reload
      expect(user.name).to eq('renamed-owner')
      expect(user.authenticate('password')).to be_truthy
      expect(mail_deliveries).to be_empty
    end

    it 'changes the display name and nsfw level' do
      log_in_as(user)
      update_user(display_name: 'Shiny Name', nsfw_level: 3)
      expect(response).to redirect_to(users_path_for(user))
      user.reload
      expect(user.display_name).to eq('Shiny Name')
      expect(user.nsfw_level).to eq(3)
    end

    it 'changes the password' do
      log_in_as(user)
      update_user(password: 'brandnew1', password_confirmation: 'brandnew1')
      expect(response).to redirect_to(users_path_for(user))
      user.reload
      expect(user.authenticate('brandnew1')).to be_truthy
      expect(user.authenticate('password')).to be(false)
    end

    it 're-renders the form when the new password confirmation mismatches' do
      log_in_as(user)
      update_user(password: 'brandnew1', password_confirmation: 'brandnew2')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Password confirmation doesn't match Password")
      expect(user.reload.authenticate('password')).to be_truthy
    end

    it 're-renders the form when the name is taken (case-insensitively)' do
      other
      log_in_as(user)
      update_user(name: 'OTHER-PERSON')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('User Credentials')
      # The edit form has no name field, so the uniqueness error is never displayed.
      expect(page_text).not_to include('Name has already been taken')
      expect(user.reload.name).to eq('profile-owner')
    end

    it 're-renders the form for an invalid display name' do
      log_in_as(user)
      update_user(display_name: ' leading space')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Display Name is invalid')
    end

    it 'ignores non-permitted attributes like is_admin' do
      log_in_as(user)
      update_user(is_admin: true, approved: false, display_name: 'ok')
      user.reload
      expect(user.is_admin).to be_falsey
      expect(user.approved).to be(true)
    end

    it 'resets email verification and sends a new verification mail when the email changes' do
      user.update_retain_password(email_verified: true)
      log_in_as(user)
      update_user(email: 'New-Address@Example.com')
      expect(response).to redirect_to(users_path_for(user))
      user.reload
      expect(user.email).to eq('new-address@example.com')
      expect(user.email_verified).to be(false)
      expect(user.verified).to be(true)
      expect(user.email_pending_verification).to eq('new-address@example.com')

      expect(mail_deliveries.size).to eq(1)
      expect(mail_deliveries.last.to).to eq(['new-address@example.com'])
      expect(mail_deliveries.last.subject).to eq('profile-owner, please verify your email address for Do Art Daily')
      expect(mail_deliveries.last.text_part.body.to_s)
        .to match(%r{http://localhost:3000/users/#{user.id}/email_verification/\S+})
    end

    it 'treats an email differing only in case as a change (comparison is case-sensitive)' do
      user.update_retain_password(email_verified: true)
      log_in_as(user)
      update_user(email: 'OWNER@example.com')
      expect(response).to redirect_to(users_path_for(user))
      expect(user.reload.email).to eq('owner@example.com')
      expect(user.email_verified).to be(false)
      expect(mail_deliveries.size).to eq(1)
    end

    it 'does not touch verification when the same email is submitted' do
      user.update_retain_password(email_verified: true)
      log_in_as(user)
      update_user(email: 'owner@example.com', display_name: 'same-mail')
      expect(user.reload.email_verified).to be(true)
      expect(mail_deliveries).to be_empty
    end

    it 'refuses an email change within 5 minutes of the last verification mail' do
      user.send_email_verification
      mail_deliveries.clear
      log_in_as(user)
      travel 2.minutes
      update_user(email: 'another@example.com')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('User Credentials')
      expect(flash[:danger]).to eq('You have changed your email address too recently to do that!')
      expect(user.reload.email).to eq('owner@example.com')
      expect(mail_deliveries).to be_empty
    end

    it 'allows a non-email change within 5 minutes of a verification mail' do
      user.send_email_verification
      log_in_as(user)
      update_user(display_name: 'still-ok')
      expect(response).to redirect_to(users_path_for(user))
    end

    it 're-renders for an invalid new email' do
      log_in_as(user)
      update_user(email: 'nope')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Email is invalid')
      expect(user.reload.email).to eq('owner@example.com')
    end

    it 'lets a verified user upload an avatar' do
      log_in_as(user)
      update_user(avatar: png_upload)
      expect(response).to redirect_to(users_path_for(user))
      expect(user.reload.avatar.url).to include('lastan_1.png')
      expect(user.avatar.url).to eq('/users/profile-owner/avatar/lastan_1.png')
    end

    it 'refuses avatar upload for unverified users with the unverified page' do
      user.update_retain_password(verified: false)
      log_in_as(user)
      update_user(avatar: png_upload, display_name: 'with-avatar')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to verify your email address before you can do that.')
      expect(flash[:danger]).to eq('You must verify your account before changing your avatar!')
      user.reload
      expect(user.avatar.url).to be_nil
      expect(user.display_name).to be_nil
    end

    it 'lets unverified users change other fields' do
      user.update_retain_password(verified: false)
      log_in_as(user)
      update_user(display_name: 'no-avatar')
      expect(response).to redirect_to(users_path_for(user))
      expect(user.reload.display_name).to eq('no-avatar')
    end
  end

  describe 'GET /users/:id/delete' do
    it 'requires login' do
      get "/users/#{user.id}/delete"
      expect(response).to have_http_status(:forbidden)
    end

    it 'rejects other users' do
      log_in_as(other)
      get "/users/#{user.id}/delete"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
    end

    it 'renders the confirmation page for the owner' do
      log_in_as(user)
      get "/users/#{user.id}/delete"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Are you sure?')
      expect(page_text).to include('Submit Feedback (optional)')
      expect(page_text).to include('Note: you will have 14 days to cancel account deletion.')
    end

    it 'offers cancellation when already marked for deletion' do
      user.update_retain_password(marked_for_deletion: true, deletion_date: Date.new(2022, 7, 29))
      log_in_as(user)
      get "/users/#{user.id}/delete"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Click here to cancel account deletion')
      expect(response.body).to include("/users/#{user.id}/cancel_delete")
      expect(page_text).not_to include('Are you sure?')
    end

    it 'is not blocked for banned users' do
      create(:site_ban, user: user, expiration: Date.new(2022, 8, 1))
      log_in_as(user)
      get "/users/#{user.id}/delete"
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'DELETE /users/:id' do
    it 'requires login' do
      delete "/users/#{user.id}", params: { oldpassword: 'password' }
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.marked_for_deletion).to be(false)
    end

    it 'rejects other users' do
      log_in_as(other)
      delete "/users/#{user.id}", params: { oldpassword: 'password' }
      expect(response).to have_http_status(:forbidden)
      expect(user.reload.marked_for_deletion).to be(false)
    end

    it 'marks the account for deletion 14 days out and redirects to root (user stays logged in)' do
      log_in_as(user)
      expect { delete "/users/#{user.id}", params: { oldpassword: 'password' } }
        .not_to change(UserFeedback, :count)
      expect(response).to redirect_to('http://www.example.com/')
      user.reload
      expect(user.marked_for_deletion).to be(true)
      expect(user.deletion_date).to eq(Date.new(2022, 7, 29))
      expect(User.exists?(user.id)).to be(true)
      expect(session[:user_id]).to eq(user.id)
    end

    it 'stores optional feedback as an anonymous UserFeedback' do
      log_in_as(user)
      delete "/users/#{user.id}", params: { oldpassword: 'password', body: 'Too many squirrels.' }
      feedback = UserFeedback.last
      expect(feedback.title).to eq('Account Deleted')
      expect(feedback.body).to eq('Too many squirrels.')
      expect(feedback.user_id).to be_nil
    end

    it 're-renders the delete page with an error on a wrong password' do
      # FIXED BUG (upgrade): `@user.errors[:oldpassword][0] = ...` raised FrozenError (500) on
      # Rails 6.1 and is a silent no-op on Rails 8; it now uses errors.add.
      log_in_as(user)
      delete "/users/#{user.id}", params: { oldpassword: 'nope', body: 'bye' }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Invalid Password')
      expect(user.reload.marked_for_deletion).to be(false)
      expect(UserFeedback.count).to eq(0)
    end
  end

  describe 'POST /users/:user_id/cancel_delete' do
    it 'unmarks the current user and redirects back' do
      user.update_retain_password(marked_for_deletion: true, deletion_date: Date.new(2022, 7, 29))
      log_in_as(user)
      post "/users/#{user.id}/cancel_delete", headers: { 'HTTP_REFERER' => "http://www.example.com/users/#{user.id}/delete" }
      expect(response).to redirect_to("http://www.example.com/users/#{user.id}/delete")
      expect(flash[:success]).to eq('Your account is no longer marked for deletion.')
      user.reload
      expect(user.marked_for_deletion).to be(false)
      expect(user.deletion_date).to be_nil
    end

    it 'falls back to the root path without a referer' do
      user.update_retain_password(marked_for_deletion: true, deletion_date: Date.new(2022, 7, 29))
      log_in_as(user)
      post "/users/#{user.id}/cancel_delete"
      expect(response).to redirect_to('/')
    end

    it 'always acts on the current user, ignoring the :user_id in the path' do
      # The route segment is :user_id but the action reads params[:id], which is always blank.
      user.update_retain_password(marked_for_deletion: true, deletion_date: Date.new(2022, 7, 29))
      other.update_retain_password(marked_for_deletion: true, deletion_date: Date.new(2022, 7, 29))
      log_in_as(user)
      post "/users/#{other.id}/cancel_delete"
      expect(user.reload.marked_for_deletion).to be(false)
      expect(other.reload.marked_for_deletion).to be(true)
    end

    it 'returns 204 No Content when the user is not marked for deletion' do
      log_in_as(user)
      post "/users/#{user.id}/cancel_delete"
      expect(response).to have_http_status(:no_content)
      expect(flash[:success]).to be_nil
    end

    it 'raises when nobody is logged in' do
      # PINNED BUG: no auth filter on cancel_delete; current_user is nil -> NoMethodError.
      expect { post "/users/#{user.id}/cancel_delete" }.to raise_error(NoMethodError)
    end
  end

  describe 'GET /users/:id/submissions' do
    it 'shows an empty state' do
      get "/users/#{user.id}/submissions"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('profile-owner - Submissions')
      expect(page_text).to include('This user has no submissions!')
    end

    it 'lists the user submissions newest first' do
      old = create(:submission, user: user, title: 'Older Work', created_at: 2.days.ago)
      new = create(:submission, user: user, title: 'Newer Work', created_at: 1.day.ago)
      create(:submission, user: other, title: 'Someone Elses')
      get "/users/#{user.id}/submissions"
      expect(page_text).to include('Older Work')
      expect(page_text).to include('Newer Work')
      expect(page_text).not_to include('Someone Elses')
      expect(response.body.index("/submissions/#{new.id}\"")).to be < response.body.index("/submissions/#{old.id}\"")
      expect(page_text).to include('Jul 14')
    end

    it 'hides unapproved and soft-deleted work from the public' do
      create(:submission, user: user, title: 'Pending Work', approved: false)
      create(:submission, user: user, title: 'Deleted Work', soft_deleted: true)
      get "/users/#{user.id}/submissions"
      expect(page_text).to include('This user has no submissions!')
    end

    it 'shows the owner their unapproved work but not soft-deleted work' do
      create(:submission, user: user, title: 'Pending Work', approved: false)
      create(:submission, user: user, title: 'Deleted Work', soft_deleted: true)
      log_in_as(user)
      get "/users/#{user.id}/submissions"
      expect(page_text).to include('Pending Work')
      expect(page_text).not_to include('Deleted Work')
      expect(response.body).to include('title="Unapproved"')
    end

    it 'shows moderators everything' do
      create(:submission, user: user, title: 'Pending Work', approved: false)
      create(:submission, user: user, title: 'Deleted Work', soft_deleted: true)
      log_in_as(moderator_user)
      get "/users/#{user.id}/submissions"
      expect(page_text).to include('Pending Work')
      expect(page_text).to include('Deleted Work')
      expect(response.body).to include('title="Soft Deleted"')
    end

    it 'paginates 25 per page' do
      26.times { |i| create(:submission, user: user, title: "Work #{i}", created_at: (30 - i).hours.ago) }
      get "/users/#{user.id}/submissions"
      expect(page_text).to match(/Displaying \w+ 1 - 25 of 26 in total/)
      expect(page_text).not_to include('Work 0 ')
      get "/users/#{user.id}/submissions", params: { page: 2 }
      expect(page_text).to match(/Displaying \w+ 26 - 26 of 26 in total/)
      expect(page_text).to include('Work 0')
    end

    it 'raises RecordNotFound for an unknown user' do
      expect { get '/users/999999/submissions' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
