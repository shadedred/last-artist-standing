# frozen_string_literal: true

# Pins FollowersController#follow / #unfollow.
RSpec.describe 'Accounts: followers' do
  let!(:follower) { create(:user, name: 'fan') }
  let!(:artist) { create(:user, name: 'artist') }

  describe 'POST /follow/:id' do
    it 'requires login' do
      post "/follow/#{artist.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
      expect(Follower.count).to eq(0)
    end

    it 'requires a verified account' do
      follower.update_retain_password(verified: false)
      log_in_as(follower)
      post "/follow/#{artist.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to verify your email address before you can do that.')
      expect(Follower.count).to eq(0)
    end

    it 'creates the follow and redirects back to the referer' do
      log_in_as(follower)
      post "/follow/#{artist.id}", headers: { 'HTTP_REFERER' => 'http://www.example.com/users' }
      expect(response).to redirect_to('http://www.example.com/users')
      expect(Follower.where(user_id: follower.id, following_id: artist.id).count).to eq(1)
    end

    it "falls back to the followed user's profile without a referer" do
      log_in_as(follower)
      post "/follow/#{artist.id}"
      expect(response).to redirect_to("/users/#{artist.id}")
    end

    it 'is idempotent' do
      log_in_as(follower)
      post "/follow/#{artist.id}"
      post "/follow/#{artist.id}"
      expect(Follower.where(user_id: follower.id, following_id: artist.id).count).to eq(1)
    end

    it 'allows following yourself' do
      log_in_as(follower)
      post "/follow/#{follower.id}"
      expect(Follower.where(user_id: follower.id, following_id: follower.id).count).to eq(1)
    end

    it 'does not block banned users' do
      create(:site_ban, user: follower)
      log_in_as(follower)
      post "/follow/#{artist.id}"
      expect(Follower.count).to eq(1)
    end

    it 'raises RecordNotFound for an unknown user' do
      log_in_as(follower)
      expect { post '/follow/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'POST /unfollow/:id' do
    it 'requires login' do
      create(:follower, user: follower, following: artist)
      post "/unfollow/#{artist.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Follower.count).to eq(1)
    end

    it 'requires a verified account' do
      create(:follower, user: follower, following: artist)
      follower.update_retain_password(verified: false)
      log_in_as(follower)
      post "/unfollow/#{artist.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Follower.count).to eq(1)
    end

    it 'removes the follow and redirects back' do
      create(:follower, user: follower, following: artist)
      log_in_as(follower)
      post "/unfollow/#{artist.id}", headers: { 'HTTP_REFERER' => "http://www.example.com/users/#{follower.id}/edit" }
      expect(response).to redirect_to("http://www.example.com/users/#{follower.id}/edit")
      expect(Follower.count).to eq(0)
    end

    it 'only removes the current user\'s follow' do
      create(:follower, user: follower, following: artist)
      third = create(:user)
      create(:follower, user: third, following: artist)
      log_in_as(follower)
      post "/unfollow/#{artist.id}"
      expect(Follower.where(following_id: artist.id).pluck(:user_id)).to eq([third.id])
    end

    it 'silently redirects when not following' do
      log_in_as(follower)
      post "/unfollow/#{artist.id}"
      expect(response).to redirect_to("/users/#{artist.id}")
    end

    it 'raises RecordNotFound for an unknown user' do
      log_in_as(follower)
      expect { post '/unfollow/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  it 'reflects follow state on the profile page' do
    log_in_as(follower)
    post "/follow/#{artist.id}"
    get "/users/#{artist.id}"
    expect(response.body).to include("/unfollow/#{artist.id}")
    post "/unfollow/#{artist.id}"
    get "/users/#{artist.id}"
    expect(response.body).to include("/follow/#{artist.id}")
    expect(response.body).not_to include("action=\"/unfollow/#{artist.id}\"")
  end
end
