# frozen_string_literal: true

# Characterization specs for browsing, viewing and moderating submissions.
# (Create/update/destroy and file storage live in submission_uploads_spec.rb.)
RSpec.describe 'Submissions' do
  let(:nsfw_thumb) { 'https://s3.us-east-2.amazonaws.com/do-art-daily-public/Content+Filter+Thumb.png' }

  def submission_link_positions(*subs)
    subs.map { |s| response.body.index(%(href="/submissions/#{s.id}")) }
  end

  describe 'GET /submissions' do
    let(:artist) { create(:user, name: 'artist-a') }

    it "lists today's submissions newest first for a logged out visitor" do
      older = create(:submission, user: artist, created_at: 2.hours.ago)
      newer = create(:submission, user: artist, created_at: 1.hour.ago)
      yesterday = create(:submission, user: artist, created_at: 1.day.ago)

      get '/submissions'

      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Today's Submissions")
      expect(response.body).not_to include(%(href="/submissions/#{yesterday.id}"))
      newer_pos, older_pos = submission_link_positions(newer, older)
      expect(newer_pos).to be < older_pos
      expect(page_text).to include('artist-a')
      expect(page_text).to include('Prev Day')
      expect(page_text).not_to include('Next Day')
    end

    it 'filters by the date param and shows a Next Day link' do
      yesterday = create(:submission, user: artist, created_at: Time.utc(2022, 7, 14, 8))
      today = create(:submission, user: artist)

      get '/submissions', params: { date: '2022-07-14' }

      expect(response).to have_http_status(:ok)
      expect(page_text).to include('July 14, 2022 Submissions')
      expect(page_text).to include('Next Day')
      expect(response.body).to include(%(href="/submissions/#{yesterday.id}"))
      expect(response.body).not_to include(%(href="/submissions/#{today.id}"))
    end

    it 'formats single-digit days with %e padding' do
      get '/submissions', params: { date: '2022-07-05' }
      expect(page_text).to include('July 5, 2022 Submissions')
    end

    it 'crashes on an unparseable date' do
      # PINNED BUG: Date.parse on user input is not rescued; garbage dates raise (500 in production).
      expect { get '/submissions', params: { date: 'not-a-date' } }.to raise_error(Date::Error)
    end

    it 'hides unapproved, soft deleted and marked-for-death submissions from visitors' do
      visible = create(:submission, user: artist)
      unapproved = create(:submission, user: artist, approved: false)
      soft_deleted = create(:submission, user: artist, soft_deleted: true)
      doomed = create(:submission, user: create(:user, marked_for_death: true))

      get '/submissions'

      expect(response.body).to include(%(href="/submissions/#{visible.id}"))
      [unapproved, soft_deleted, doomed].each do |s|
        expect(response.body).not_to include(%(href="/submissions/#{s.id}"))
      end
    end

    it "shows a logged in user their own unapproved submissions but not other people's" do
      viewer = create(:user)
      own = create(:submission, user: viewer, approved: false)
      other = create(:submission, user: artist, approved: false)
      log_in_as(viewer)

      get '/submissions'

      expect(response.body).to include(%(href="/submissions/#{own.id}"))
      expect(response.body).not_to include(%(href="/submissions/#{other.id}"))
      expect(response.body).to include('title="Unapproved"')
    end

    it 'shows moderators everything, including soft deleted and marked-for-death' do
      unapproved = create(:submission, user: artist, approved: false)
      soft_deleted = create(:submission, user: artist, soft_deleted: true)
      doomed = create(:submission, user: create(:user, marked_for_death: true))
      log_in_as(moderator_user)

      get '/submissions'

      [unapproved, soft_deleted, doomed].each do |s|
        expect(response.body).to include(%(href="/submissions/#{s.id}"))
      end
      expect(response.body).to include('title="Soft Deleted"')
    end

    it 'bubbles submissions from followed users to the top' do
      viewer = create(:user)
      followed = create(:user, name: 'followed-artist')
      followed_sub = create(:submission, user: followed, created_at: 3.hours.ago)
      newest = create(:submission, user: artist, created_at: 1.hour.ago)
      create(:follower, user: viewer, following: followed)

      get '/submissions'
      newest_pos, followed_pos = submission_link_positions(newest, followed_sub)
      expect(newest_pos).to be < followed_pos

      log_in_as(viewer)
      get '/submissions'
      newest_pos, followed_pos = submission_link_positions(newest, followed_sub)
      expect(followed_pos).to be < newest_pos
      expect(response.body).to include('followed-user')
    end

    it 'does not reorder for a logged in user who follows nobody' do
      viewer = create(:user)
      older = create(:submission, user: artist, created_at: 3.hours.ago)
      newer = create(:submission, user: artist, created_at: 1.hour.ago)
      log_in_as(viewer)

      get '/submissions'
      newer_pos, older_pos = submission_link_positions(newer, older)
      expect(newer_pos).to be < older_pos
      expect(response.body).not_to include('followed-user')
    end

    it 'replaces thumbnails above the viewer content level with the content filter thumb' do
      safe = create(:submission, user: artist, nsfw_level: 1)
      explicit = create(:submission, user: artist, nsfw_level: 3)

      get '/submissions'
      expect(response.body).to include("/submissions/artist-a/drawing/#{safe.id}/thumb_lastan_1.png")
      expect(response.body).not_to include("/submissions/artist-a/drawing/#{explicit.id}/thumb_lastan_1.png")
      expect(response.body).to include(nsfw_thumb)

      log_in_as(create(:user, nsfw_level: 3))
      get '/submissions'
      expect(response.body).to include("/submissions/artist-a/drawing/#{explicit.id}/thumb_lastan_1.png")
      expect(response.body).to include("/submissions/artist-a/drawing/#{explicit.id}/lastan_1.png")
      expect(response.body).not_to include(nsfw_thumb)
    end

    it 'filters by content level for logged in users with the default level' do
      questionable = create(:submission, user: artist, nsfw_level: 2)
      log_in_as(create(:user))
      get '/submissions'
      expect(response.body).to include(%(href="/submissions/#{questionable.id}"))
      expect(response.body).to include(nsfw_thumb)
    end

    it 'shows the comment count icon when a submission has comments' do
      create(:submission, user: artist, num_comments: 4)
      get '/submissions'
      expect(response.body).to include('title="Has Comments"')
    end
  end

  describe 'GET /submissions/:id' do
    let(:artist) { create(:user, name: 'artist-s', display_name: 'Artist Display') }
    let(:submission) do
      create(:submission, user: artist, title: 'Sunset', description: 'A **bold** sky', time: 45)
    end

    before do
      ChallengeEntry.create!(challenge_id: 1, submission: submission, user: artist)
      ChallengeEntry.create!(challenge: current_season, submission: submission, user: artist)
    end

    it 'is public and shows details, challenges and the drawing' do
      get "/submissions/#{submission.id}"

      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Artist Display')
      expect(page_text).to include('Time Spent: 45 minutes')
      expect(page_text).to include('Content Level: Safe')
      expect(page_text).to include('Submitted at 12:00, Jul 15, 2022')
      expect(page_text).to include('Do Art Daily')
      expect(page_text).to include('Summer Challenge 2022')
      expect(response.body).to include('<strong>bold</strong>')
      expect(response.body).to include("/submissions/artist-s/drawing/#{submission.id}/lastan_1.png")
      expect(page_text).to include('You must be logged in to comment.')
      expect(page_text).not_to include('Moderation')
    end

    it 'shows "unspecified" when no time is set and Untitled for blank titles' do
      s = create(:submission, user: artist)
      get "/submissions/#{s.id}"
      expect(page_text).to include('Time Spent: unspecified')
      expect(response.body).to include('alt="Untitled"')
    end

    it 'shows the full drawing even for nsfw submissions to logged out visitors' do
      explicit = create(:submission, user: artist, nsfw_level: 3)
      get "/submissions/#{explicit.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Content Level: Explicit')
      expect(response.body).to include("/submissions/artist-s/drawing/#{explicit.id}/lastan_1.png")
    end

    it 'links previous/next submissions using the content filter avatar for nsfw neighbours' do
      prev_sub = create(:submission, user: artist, nsfw_level: 1)
      current = create(:submission, user: artist)
      get "/submissions/#{current.id}"
      expect(response.body).to include(%(href="/submissions/#{prev_sub.id}"))
      expect(page_text).to include("Previous Submission by Artist Display")
      expect(page_text).to include('Last submission!')
    end

    it 'shows owner controls to the owner on the day of submission' do
      log_in_as(artist)
      get "/submissions/#{submission.id}"
      expect(response.body).to include(%(href="/submissions/#{submission.id}/edit"))
      expect(response.body).to include('fa fa-trash')
    end

    it 'shows only the edit control to the owner on a later day' do
      submission.update_column(:created_at, 2.days.ago)
      log_in_as(artist)
      get "/submissions/#{submission.id}"
      expect(response.body).to include(%(href="/submissions/#{submission.id}/edit"))
      expect(response.body).not_to include('fa fa-trash')
    end

    it 'shows the moderation panel to moderators' do
      log_in_as(moderator_user)
      get "/submissions/#{submission.id}"
      expect(page_text).to include('Moderation')
      expect(page_text).to include('Disapprove')
      expect(page_text).to include('Soft Delete')
    end

    it 'raises RecordNotFound for a missing id' do
      expect { get '/submissions/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end

    context 'when soft deleted' do
      before { submission.update!(soft_deleted: true, soft_deleted_by: create(:user, name: 'the-mod').id) }

      it 'is hidden from visitors with 403' do
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include('Oops! This submission was hidden by moderation.')
      end

      it 'is hidden from the owner too' do
        log_in_as(artist)
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include('This submission was hidden by moderation.')
      end

      it 'is visible to moderators with a soft-deleted banner' do
        log_in_as(moderator_user)
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Soft Deleted by the-mod')
        expect(page_text).to include('Undo Soft Delete')
      end

      it 'raises DoubleRenderError when also unapproved and viewed by a non-owner' do
        submission.update!(approved: false)
        # PINNED BUG: show calls render_hidden twice (soft deleted + unapproved) without returning.
        expect { get "/submissions/#{submission.id}" }.to raise_error(AbstractController::DoubleRenderError)
      end

      it 'renders the soft-deleted message once for the unapproved owner' do
        submission.update!(approved: false)
        log_in_as(artist)
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include('This submission was hidden by moderation.')
      end
    end

    context 'when unapproved' do
      before { submission.update!(approved: false) }

      it 'is hidden from visitors' do
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include('Oops! This submission has not been approved by moderation yet.')
      end

      it 'is hidden from other logged in users' do
        log_in_as(create(:user))
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:forbidden)
      end

      it 'is visible to the owner with an unapproved banner' do
        log_in_as(artist)
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Unapproved')
        expect(page_text).to include('Your submission is invisible until approved by a moderator.')
      end

      it 'is visible to moderators with Approve and Approve/Next buttons' do
        log_in_as(moderator_user)
        get "/submissions/#{submission.id}"
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Approve/Next')
      end
    end
  end

  describe 'GET /submissions/new' do
    it 'requires login' do
      get '/submissions/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Las-tan says you need to log in to do that.')
    end

    it 'requires a verified account' do
      log_in_as(create(:user, verified: false))
      get '/submissions/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to verify your email address')
    end

    it 'blocks banned users' do
      user = create(:user)
      create(:site_ban, user: user, reason: 'spamming')
      log_in_as(user)
      get '/submissions/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now. Your ban will expire on Jul 25.')
      expect(page_text).to include('Reason: spamming')
    end

    it 'ignores expired bans' do
      user = create(:user)
      create(:site_ban, user: user, expiration: 1.day.ago)
      log_in_as(user)
      get '/submissions/new'
      expect(response).to have_http_status(:ok)
    end

    it 'renders the form listing active custom participations only' do
      user = create(:user, dad_frequency: 3)
      custom = create(:challenge, name: 'Ink Week', start_date: 2.days.ago.to_date)
      inactive = create(:challenge, name: 'Old Thing', start_date: 2.days.ago.to_date)
      create(:participation, user: user, challenge: custom, active: true)
      create(:participation, user: user, challenge: inactive, active: false)
      create(:participation, user: user, challenge: dad_challenge, active: true,
                             last_submission_date: 1.day.ago.to_date, next_submission_date: 2.days.from_now.to_date)
      log_in_as(user)

      get '/submissions/new'

      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Ink Week')
      expect(page_text).not_to include('Old Thing')
      expect(page_text).to match(/Seasonal Challenge:\s*Summer Challenge 2022/)
      expect(page_text).to match(/Summer Challenge 2022: 69 days left\./)
      expect(page_text).to include('You are not participating in houses.')
      expect(response.body).to include(%(name="#{custom.id}"))
      expect(response.body).not_to include(%(name="1" id="1"))
      expect(response.body).to match(/<option selected="selected" value="3">Every 3 Days/)
    end

    it 'crashes when the DAD participation has no next_submission_date yet' do
      user = create(:user)
      create(:participation, user: user, challenge: dad_challenge, active: true)
      log_in_as(user)
      # PINNED BUG: PagesHelper#days_to_deadline does nil - Date when the rollover has not yet set
      # next_submission_date on a fresh DAD participation (the layout/form renders the streak status).
      expect { get '/submissions/new' }.to raise_error(ActionView::Template::Error) { |e| expect(e.cause).to be_a(NoMethodError) }
    end

    it 'shows house time when the user is in a house this month' do
      user = create(:user)
      create(:house_participation, user: user, house: create(:house), score: 125)
      log_in_as(user)
      get '/submissions/new'
      expect(page_text).to include('You have earned 2 hr and 5 min for your house this month')
    end

    it 'warns when the rollover has not run today' do
      SiteStatus.first.update!(current_rollover: 1.day.ago.to_date)
      log_in_as(create(:user))
      get '/submissions/new'
      expect(page_text).to include('WARNING! The rollover script has not completed yet.')
    end

    {
      0 => 1,
      2 => 2,
      4 => 4
    }.each do |level, limit|
      it "shows the daily limit message at level #{level} once #{limit} submission(s) were made" do
        user = create(:user, highest_level: level)
        create_list(:submission, limit, user: user)
        log_in_as(user)
        get '/submissions/new'
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Max Daily Submissions Reached')
        expect(page_text).to include("You have reached your daily submission limit (currently #{limit}).")
      end
    end

    it 'shows the form below the limit' do
      user = create(:user, highest_level: 2)
      create(:submission, user: user)
      log_in_as(user)
      get '/submissions/new'
      expect(page_text).not_to include('Max Daily Submissions Reached')
      expect(page_text).to include('New Submission')
    end

    it 'has no daily limit at level 5' do
      user = create(:user, highest_level: 5)
      create_list(:submission, 6, user: user)
      log_in_as(user)
      get '/submissions/new'
      expect(page_text).not_to include('Max Daily Submissions Reached')
    end

    it "only counts today's submissions towards the limit" do
      user = create(:user)
      create(:submission, user: user, created_at: 1.day.ago)
      log_in_as(user)
      get '/submissions/new'
      expect(page_text).not_to include('Max Daily Submissions Reached')
    end
  end

  describe 'POST /submissions/:id/mod_action' do
    let(:artist) { create(:user, name: 'artist-m') }
    let(:mod) { moderator_user(name: 'the-mod') }
    let(:submission) { create(:submission, user: artist, title: 'Piece', time: 30) }

    def mod_action(sub, params)
      post "/submissions/#{sub.id}/mod_action", params: params
    end

    it 'requires login' do
      mod_action(submission, toggle_approve: '')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'is forbidden for non-moderators' do
      log_in_as(artist)
      mod_action(submission, toggle_approve: '')
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Las-tan says you're not allowed to do that!")
      expect(submission.reload.approved).to be(true)
    end

    it 'is allowed for admins' do
      log_in_as(admin_user)
      mod_action(submission, toggle_approve: '')
      expect(response).to redirect_to("/submissions/#{submission.id}")
      expect(submission.reload.approved).to be(false)
    end

    it 'toggles approval and logs it, with or without a reason' do
      log_in_as(mod)

      mod_action(submission, toggle_approve: '')
      expect(response).to redirect_to("/submissions/#{submission.id}")
      expect(submission.reload.approved).to be(false)
      log = ModeratorLog.last
      expect(log.action).to eq('the-mod has disapproved Piece by artist-m.')
      expect(log.reason).to be_nil
      expect(log.user_id).to eq(mod.id)
      expect(log.target).to eq(submission)

      mod_action(submission, toggle_approve: '', reason: 'ok now')
      expect(submission.reload.approved).to be(true)
      expect(ModeratorLog.last.action).to eq('the-mod has approved Piece by artist-m.')
      expect(ModeratorLog.last.reason).to eq('ok now')
    end

    it 'approve/next redirects to the oldest other unapproved submission' do
      submission.update!(approved: false)
      newer = create(:submission, user: artist, approved: false, created_at: 1.hour.ago)
      older = create(:submission, user: artist, approved: false, created_at: 2.hours.ago)
      create(:submission, user: artist, approved: false, soft_deleted: true, created_at: 3.hours.ago)
      create(:submission, user: create(:user, marked_for_death: true), approved: false,
                          created_at: 4.hours.ago)
      log_in_as(mod)

      mod_action(submission, toggle_approve: 'next')

      expect(response).to redirect_to("/submissions/#{older.id}")
      expect(submission.reload.approved).to be(true)
      expect(newer.reload.approved).to be(false)
    end

    it 'approve/next redirects to moderation with a flash when none remain' do
      submission.update!(approved: false)
      log_in_as(mod)

      mod_action(submission, toggle_approve: 'next')

      expect(response).to redirect_to('/moderation')
      expect(flash[:success]).to eq('No more submissions to approve! Great work!')
    end

    it 'soft deletes and restores with a reason' do
      log_in_as(mod)

      mod_action(submission, toggle_soft_delete: '', reason: 'rule 1')
      expect(response).to redirect_to("/submissions/#{submission.id}")
      submission.reload
      expect(submission.soft_deleted).to be(true)
      expect(submission.soft_deleted_by).to eq(mod.id)
      expect(ModeratorLog.last.action).to eq('the-mod has soft deleted Piece by artist-m.')
      expect(ModeratorLog.last.reason).to eq('rule 1')

      mod_action(submission, toggle_soft_delete: '', reason: 'appeal')
      submission.reload
      expect(submission.soft_deleted).to be(false)
      expect(submission.soft_deleted_by).to eq(mod.id)
      expect(ModeratorLog.last.action).to eq('the-mod has reverted soft deletion on Piece by artist-m.')
    end

    it 'ignores soft delete, nsfw and time changes without a reason' do
      log_in_as(mod)
      expect do
        mod_action(submission, toggle_soft_delete: '')
        mod_action(submission, toggle_soft_delete: '', reason: '')
        mod_action(submission, change_nsfw: '3')
        mod_action(submission, change_time: '99')
      end.not_to change(ModeratorLog, :count)
      expect(response).to redirect_to("/submissions/#{submission.id}")
      submission.reload
      expect([submission.soft_deleted, submission.nsfw_level, submission.time]).to eq([false, 1, 30])
    end

    it 'changes the nsfw level' do
      log_in_as(mod)
      mod_action(submission, change_nsfw: '2', reason: 'nudity')
      expect(submission.reload.nsfw_level).to eq(2)
      expect(ModeratorLog.last.action).to eq('the-mod has changed the content level of Piece by artist-m to Questionable.')
    end

    it 'silently fails to save an out-of-range nsfw level but still logs it' do
      log_in_as(mod)
      mod_action(submission, change_nsfw: '7', reason: 'oops')
      expect(response).to redirect_to("/submissions/#{submission.id}")
      expect(submission.reload.nsfw_level).to eq(1)
      expect(ModeratorLog.last.action).to eq('the-mod has changed the content level of Piece by artist-m to .')
    end

    it 'changes the time and adjusts this month house points' do
      hp = create(:house_participation, user: artist, house: create(:house), score: 100)
      log_in_as(mod)

      mod_action(submission, change_time: '50', reason: 'typo')

      expect(submission.reload.time).to eq(50)
      expect(hp.reload.score).to eq(120)
      expect(ModeratorLog.last.action).to eq('the-mod has changed the time spent of Piece by artist-m to 50.')
      expect(ModeratorLog.last.reason).to eq('typo')
    end

    it 'does not adjust house points for submissions from a previous month' do
      submission.update_column(:created_at, Time.utc(2022, 6, 30, 12))
      hp = create(:house_participation, user: artist, house: create(:house), score: 100)
      log_in_as(mod)
      mod_action(submission, change_time: '50', reason: 'typo')
      expect(submission.reload.time).to eq(50)
      expect(hp.reload.score).to eq(100)
    end

    it 'does nothing but redirect when no action key is given' do
      log_in_as(mod)
      expect { mod_action(submission, reason: 'x') }.not_to change(ModeratorLog, :count)
      expect(response).to redirect_to("/submissions/#{submission.id}")
    end

    it 'raises RecordNotFound for a missing submission' do
      log_in_as(mod)
      expect { post '/submissions/999999/mod_action', params: { toggle_approve: '' } }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end
end
