# frozen_string_literal: true

# Characterization specs for /notifications (HTML + JSON) and mark_as_read.
RSpec.describe 'Notifications' do
  let(:user) { create(:user, name: 'recipient', display_name: 'Recip') }
  let(:submission) { create(:submission, user: user) }
  let(:comment) { create(:comment, source: submission) }

  def notify(attrs = {})
    Notification.create!({ user: user, source: comment, body: 'Someone commented',
                           url: "http://www.example.com/submissions/#{submission.id}##{comment.id}" }.merge(attrs))
  end

  describe 'logged out' do
    it 'GET /notifications is 403' do
      get '/notifications'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'GET /notifications.json is 403 and renders the HTML unauthenticated page' do
      get '/notifications.json'
      expect(response).to have_http_status(:forbidden)
      # Only an .html.slim template exists; Rails 6.1 still renders it for a .json request.
      expect(response.media_type).to eq('text/html')
      expect(page_text).to include('you need to log in')
    end

    it 'POST /notifications/mark_as_read is 403' do
      post '/notifications/mark_as_read'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end
  end

  describe 'GET /notifications (html)' do
    it 'lists own notifications newest first and marks unread ones read' do
      old_read = notify(body: 'old one', created_at: 2.days.ago, read_at: 1.day.ago)
      older = notify(body: 'older unread', created_at: 1.hour.ago)
      newer = notify(body: 'newer unread')
      other = Notification.create!(user: create(:user), source: comment, body: 'not mine')
      log_in_as(user)

      get '/notifications'

      expect(response).to have_http_status(:ok)
      expect(page_text).to include('NotificationsMessageTime ReceivedRead At')
      expect(page_text).not_to include('not mine')
      body = response.body
      expect(body.index('newer unread')).to be < body.index('older unread')
      expect(body.index('older unread')).to be < body.index('old one')
      expect(body).to include(%(href="http://www.example.com/submissions/#{submission.id}##{comment.id}"))

      expect(newer.reload.read_at).to eq(IntegrationHelpers::FROZEN_NOW)
      expect(older.reload.read_at).to eq(IntegrationHelpers::FROZEN_NOW)
      expect(old_read.reload.read_at).to eq(IntegrationHelpers::FROZEN_NOW - 1.day)
      expect(other.reload.read_at).to be_nil
    end

    it 'renders the read_at of notifications that were just marked' do
      notify(body: 'fresh')
      log_in_as(user)
      get '/notifications'
      # @notifications is loaded after update_all, so the freshly-marked time is shown
      expect(page_text).to include('fresh2022-07-15 12:00:00 UTC2022-07-15 12:00:00 UTC')
    end

    it 'renders an empty href for notifications without a url' do
      notify(body: 'no link', url: nil)
      log_in_as(user)
      get '/notifications'
      expect(response.body).to include('<a href="">no link</a>')
    end

    it 'renders an empty table when there are none' do
      log_in_as(user)
      get '/notifications'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Notifications')
    end
  end

  describe 'GET /notifications.json' do
    it 'returns only unread notifications in the pinned shape without marking them read' do
      unread = notify(body: 'unread body')
      notify(body: 'read body', read_at: 1.hour.ago)
      Notification.create!(user: create(:user), source: comment, body: 'not mine')
      log_in_as(user)

      get '/notifications.json'

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('application/json')
      expect(JSON.parse(response.body)).to eq([
        {
          'recipient' => 'Recip',
          'recipient_id' => user.id,
          'source' => comment.id,
          'source_type' => 'Comment',
          'body' => 'unread body',
          'url' => "http://www.example.com/submissions/#{submission.id}##{comment.id}"
        }
      ])
      expect(unread.reload.read_at).to be_nil
    end

    it 'returns [] when nothing is unread' do
      log_in_as(user)
      get '/notifications.json'
      expect(JSON.parse(response.body)).to eq([])
    end

    it 'falls back to the user name when there is no display name and keeps nil urls' do
      plain = create(:user, name: 'plainname')
      Notification.create!(user: plain, source: comment, body: 'b')
      log_in_as(plain)
      get '/notifications.json'
      expect(JSON.parse(response.body).first).to include('recipient' => 'plainname', 'url' => nil)
    end

    it 'is also served for an Accept: application/json request' do
      notify
      log_in_as(user)
      get '/notifications', headers: { 'Accept' => 'application/json' }
      expect(response.media_type).to eq('application/json')
      expect(JSON.parse(response.body).size).to eq(1)
    end
  end

  describe 'POST /notifications/mark_as_read' do
    it 'marks only own unread notifications as read and returns success JSON' do
      mine = notify
      previously = notify(read_at: 3.days.ago)
      theirs = Notification.create!(user: create(:user), source: comment, body: 'x')
      log_in_as(user)

      post '/notifications/mark_as_read'

      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)).to eq('success' => true)
      expect(mine.reload.read_at).to eq(IntegrationHelpers::FROZEN_NOW)
      expect(previously.reload.read_at).to eq(IntegrationHelpers::FROZEN_NOW - 3.days)
      expect(theirs.reload.read_at).to be_nil
    end

    it 'is reached by a comment created through the app end to end' do
      commenter = create(:user, highest_level: 3, name: 'poster')
      create(:submission, user: user, title: 'E2E', commentable: true).tap do |sub|
        log_in_as(commenter)
        post "/submissions/#{sub.id}/comments", params: { comment: { body: 'hey' } }
        log_in_as(user)
        get '/notifications.json'
        json = JSON.parse(response.body)
        expect(json.size).to eq(1)
        expect(json.first['body']).to eq("poster has commented on your submission E2E (ID: #{sub.id}).")
        expect(json.first['source']).to eq(Comment.last.id)
        post '/notifications/mark_as_read'
        get '/notifications.json'
        expect(JSON.parse(response.body)).to eq([])
      end
    end
  end
end
