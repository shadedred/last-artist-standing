# frozen_string_literal: true

# Regression tests for the security fixes. Each example names the attack it pins shut.
RSpec.describe 'Security hardening' do
  def doc = Nokogiri::HTML(response.body)

  describe 'external-link interstitial (/leaving_dad)' do
    ['javascript:alert(document.cookie)', 'JAVASCRIPT:alert(1)', 'vbscript:msgbox',
     'data:text/html,<script>alert(1)</script>', '//evil.example/x'].each do |link|
      it "never turns #{link.inspect} into a clickable link" do
        get '/leaving_dad', params: { external_link: link }
        expect(response).to have_http_status(:ok)
        hrefs = doc.css('a').map { |a| a['href'].to_s }
        expect(hrefs.grep(/\A\s*(javascript|data|vbscript):/i)).to be_empty
        expect(doc.css('a.btn-primary')).to be_empty
        expect(page_text).to include("This link can't be opened from Do Art Daily.")
      end
    end

    it 'still links ordinary http and https URLs' do
      %w[http://example.com/a https://example.com/b?c=d].each do |url|
        get '/leaving_dad', params: { external_link: url }
        expect(doc.css('a.btn-primary').map { |a| a['href'] }).to eq([url])
      end
    end
  end

  describe 'markdown in user content' do
    let(:author) { create(:user, highest_level: 5, approved: true) }

    it 'does not render javascript: links from a submission description' do
      description = '[click me](javascript:alert(1)) and [ok](https://example.com)'
      submission = create(:submission, user: author, approved: true, description: description)
      get "/submissions/#{submission.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(/href="\s*javascript:/i)
      expect(page_text).to include('click me')
    end
  end

  describe 'badge popovers (rendered as HTML by Bootstrap)' do
    it 'escapes a creator-chosen badge name in the popover markup' do
      user = create(:user)
      challenge = create(:challenge, creator_id: user.id)
      badge = Badge.create!(name: '<img src=x onerror=alert(1)>',
                            direct_image: 'https://example.com/b.png', challenge_id: challenge.id)
      BadgeMap.create!(badge: badge, challenge: challenge, prestige: 1, required_score: 1,
                       description: 'desc')
      Award.create!(user: user, badge: badge, prestige: 1, date_received: Date.current)

      get "/users/#{user.id}"
      expect(response).to have_http_status(:ok)
      popover = doc.css('[data-bs-toggle="popover"]').pluck('data-bs-content').join
      expect(popover).to include('&lt;img src=x onerror=alert(1)&gt;')
      expect(popover).not_to include('<img src=x')
    end
  end

  describe 'upload storage paths' do
    let(:user) { create(:user, highest_level: 5) }

    it 'keeps a ../ username inside the uploads directory' do
      user.update_columns(name: '../../evil') # rubocop:disable Rails/SkipsModelValidations
      log_in_as(user)
      post '/submissions', params: { submission: { drawing: png_upload, nsfw_level: 1 } }
      submission = Submission.last
      expect(submission).to be_present
      expect(submission.drawing.url)
        .to eq("/submissions/__/__/evil/drawing/#{submission.id}/lastan_1.png")
      stored = Rails.public_path.join('submissions', '__', '__', 'evil', 'drawing',
                                      submission.id.to_s, 'lastan_1.png')
      expect(File.exist?(stored)).to be(true)
    ensure
      FileUtils.rm_rf(Rails.public_path.join('submissions', '__'))
    end

    it 'leaves ordinary usernames (including slashes) on their existing paths' do
      user.update_columns(name: 'some/artist') # rubocop:disable Rails/SkipsModelValidations
      log_in_as(user)
      post '/submissions', params: { submission: { drawing: png_upload, nsfw_level: 1 } }
      submission = Submission.last
      expect(submission.drawing.url)
        .to eq("/submissions/some/artist/drawing/#{submission.id}/lastan_1.png")
    ensure
      FileUtils.rm_rf(Rails.public_path.join('submissions', 'some'))
    end
  end

  describe 'avatar uploads' do
    let(:user) { create(:user) }

    it 'rejects non-image content disguised as an image' do
      log_in_as(user)
      avatar = fixture_upload('html_disguised.png', 'image/png')
      patch "/users/#{user.id}", params: { oldpassword: 'password', user: { avatar: avatar } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('You are not allowed to upload')
      expect(user.reload.avatar.url).to be_nil
    end
  end

  describe 'open redirects' do
    let(:commenter) { create(:user, highest_level: 5, approved: true) }
    let(:submission) { create(:submission, user: commenter, approved: true, commentable: true) }

    it 'ignores a foreign Referer when redirecting back' do
      log_in_as(commenter)
      post "/submissions/#{submission.id}/comments", params: { comment: { body: 'hi' } },
                                                     headers: { 'Referer' => 'https://evil.example/phish' }
      expect(response).to redirect_to('http://www.example.com/')
    end

    it 'still redirects back to a same-site Referer' do
      log_in_as(commenter)
      same_site = "http://www.example.com/submissions/#{submission.id}"
      post "/submissions/#{submission.id}/comments", params: { comment: { body: 'hi' } },
                                                     headers: { 'Referer' => same_site }
      expect(response).to redirect_to(same_site)
    end
  end

  describe 'SQL built from user-influenced values' do
    it 'treats a crafted page/date parameter as data, not SQL' do
      get '/find', params: { search: "x' OR '1'='1", page: '1' }
      expect(response).to have_http_status(:ok)
      expect(page_text).not_to include('test-') # no users leak through the search
    end
  end
end
