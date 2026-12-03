# frozen_string_literal: true

# Characterization specs for PagesController (home/welcome, about, help, news,
# moderation) and LeavingDadController. Time is frozen at 2022-07-15 12:00 UTC.
RSpec.describe 'Pages' do
  let(:today) { Date.new(2022, 7, 15) }

  def doc
    Nokogiri::HTML(response.body)
  end

  def activity_messages
    # The "What's happening on DAD?" table.
    table = doc.css('table').find { |t| t.text.include?("What's happening on DAD?") }
    table.css('tbody td').map { |td| td.text.squish }
  end

  def forum_messages
    table = doc.css('table').find { |t| t.text.include?('Forum Discussion') }
    table.css('tbody td').map { |td| td.text.squish }
  end

  # Active/upcoming challenges are rendered with their first badge's avatar, and
  # the home page crashes if they have none, so give test challenges a badge.
  def badged_challenge(**attrs)
    challenge = create(:challenge, **attrs)
    create(:badge, challenge_id: challenge.id)
    challenge
  end

  def row_texts
    doc.css('tr').map { |tr| tr.css('td').map { |td| td.text.squish }.join(' ') }
  end

  def forum_links
    table = doc.css('table').find { |t| t.text.include?('Forum Discussion') }
    table.css('tbody td a').map { |a| a['href'] }
  end

  describe 'GET / and /welcome' do
    it 'renders the home page logged out with the seasonal header' do
      get '/'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Welcome to')
      expect(page_text).to include('Summer Challenge 2022: 69 days left.')
      expect(page_text).to include('Do Art Daily - Main Challenge')
      expect(page_text).to include("What's happening on DAD?")
      expect(page_text).to include('Forum Discussion')
      expect(page_text).not_to include('Moderator applications are now open.')
      # Active challenge table lists DAD and the current season.
      expect(page_text).to include('Active Challenge')
      expect(doc.css('a').map(&:text)).to include('Do Art Daily', 'Summer Challenge 2022')
    end

    it 'serves /welcome identically' do
      get '/welcome'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("What's happening on DAD?")
    end

    it 'shows the moderator applications banner while applications are open' do
      with_env('MODERATOR_APPLICATIONS_DEADLINE' => '2022-08-01') do
        get '/'
      end
      expect(page_text).to include('Moderator applications are now open.')
      expect(page_text).to include('They will be open until August 1st, 2022.')
    end

    it 'does not show the banner when the deadline is today' do
      with_env('MODERATOR_APPLICATIONS_DEADLINE' => '2022-07-15') do
        get '/'
      end
      expect(page_text).not_to include('Moderator applications are now open.')
    end

    describe 'activity feed (raw SQL UNION)' do
      let!(:artist) { create(:user, name: 'artist', display_name: 'Artsy') }
      let!(:plain) { create(:user, name: 'plainname') }

      before do
        badged_challenge(name: 'Fresh Challenge', creator_id: artist.id,
                         created_at: Time.utc(2022, 7, 15, 1))
        badged_challenge(name: 'Gone Challenge', creator_id: artist.id, soft_deleted: true,
                         created_at: Time.utc(2022, 7, 15, 2))
        badged_challenge(name: 'Lewd Challenge', creator_id: artist.id, nsfw_level: 3,
                         created_at: Time.utc(2022, 7, 15, 2, 30))
        @safe = create(:submission, user: artist, title: 'Safe Pic',
                                    created_at: Time.utc(2022, 7, 15, 3))
        @untitled = create(:submission, user: plain, title: nil,
                                        created_at: Time.utc(2022, 7, 15, 4))
        @lewd = create(:submission, user: plain, title: 'Lewd Pic', nsfw_level: 3,
                                    created_at: Time.utc(2022, 7, 15, 5))
        create(:submission, user: plain, title: 'Pending Pic', approved: false,
                            created_at: Time.utc(2022, 7, 15, 6))
        create(:submission, user: plain, title: 'Deleted Pic', soft_deleted: true,
                            created_at: Time.utc(2022, 7, 15, 7))
        @c1 = create(:comment, user: plain, source: @safe, body: 'nice',
                               created_at: Time.utc(2022, 7, 15, 8))
        @c2 = create(:comment, user: plain, source: @safe, body: 'anon nice', anonymous: true,
                               created_at: Time.utc(2022, 7, 15, 9))
        @c3 = create(:comment, user: artist, source: @lewd, body: 'lewd comment',
                               created_at: Time.utc(2022, 7, 15, 10))
      end

      it 'shows safe activity newest first for logged-out visitors' do
        get '/'
        expect(activity_messages.first(5)).to eq([
                                                   'Anonymous posted a comment on Safe Pic.',
                                                   'plainname posted a comment on Safe Pic.',
                                                   'plainname submitted Untitled.',
                                                   'Artsy submitted Safe Pic.',
                                                   "Challenge 'Fresh Challenge' was created."
                                                 ])
        links = doc.css('table').find { |t| t.text.include?("What's happening") }
                   .css('tbody a').map { |a| a['href'] }
        expect(links.first(5)).to eq([
                                       "/submissions/#{@safe.id}##{@c2.id}",
                                       "/submissions/#{@safe.id}##{@c1.id}",
                                       "/submissions/#{@untitled.id}",
                                       "/submissions/#{@safe.id}",
                                       "/challenges/#{Challenge.find_by(name: 'Fresh Challenge').id}"
                                     ])
        expect(page_text).not_to include('Lewd')
        expect(page_text).not_to include('Pending Pic')
        expect(page_text).not_to include('Deleted Pic')
        expect(page_text).not_to include('Gone Challenge')
      end

      it 'includes nsfw activity for a logged-in user with a higher nsfw level' do
        viewer = create(:user, nsfw_level: 3)
        log_in_as(viewer)
        get '/'
        expect(activity_messages).to include('Artsy posted a comment on Lewd Pic.',
                                             'plainname submitted Lewd Pic.',
                                             "Challenge 'Lewd Challenge' was created.")
        expect(activity_messages.first).to eq('Artsy posted a comment on Lewd Pic.')
      end

      it 'limits the feed to 10 rows' do
        12.times { |i| create(:submission, user: plain, title: "Bulk #{i}", created_at: Time.utc(2022, 7, 15, 11, i)) }
        get '/'
        expect(activity_messages.length).to eq(10)
        expect(activity_messages.first).to eq('plainname submitted Bulk 11.')
      end
    end

    describe 'forum activity (Preloader path)' do
      let!(:poster) { create(:user, name: 'poster') }
      let!(:board) { create(:board, title: 'General', alias: 'general') }

      before do
        @d1 = create(:discussion, user: poster, board: board, title: 'First Thread',
                                  created_at: Time.utc(2022, 7, 15, 1))
        @d2 = create(:discussion, user: poster, board: board, title: 'Secret Thread', anonymous: true,
                                  allow_anon: true, created_at: Time.utc(2022, 7, 15, 2))
        @r1 = create(:comment, user: poster, source: @d1, body: 'reply one',
                               created_at: Time.utc(2022, 7, 15, 3))
        @r2 = create(:comment, user: poster, source: @d2, body: 'anon reply', anonymous: true,
                               created_at: Time.utc(2022, 7, 15, 4))
      end

      it 'interleaves threads and replies newest first' do
        get '/'
        expect(response).to have_http_status(:ok)
        expect(forum_messages).to eq([
                                       'Anonymous replied to thread Secret Thread.',
                                       'poster replied to thread First Thread.',
                                       'Anonymous created the thread Secret Thread.',
                                       'poster created the thread First Thread.'
                                     ])
        expect(forum_links).to eq([
                                    "/forums/threads/#{@d2.id}##{@r2.id}",
                                    "/forums/threads/#{@d1.id}##{@r1.id}",
                                    "/forums/threads/#{@d2.id}",
                                    "/forums/threads/#{@d1.id}"
                                  ])
      end

      it 'describes replies to deleted threads' do
        orphan = create(:comment, user: poster, source: @d1, body: 'orphan',
                                  created_at: Time.utc(2022, 7, 15, 5))
        orphan.update_column(:source_id, 999_999)
        get '/'
        expect(forum_messages.first).to eq('poster replied to a now deleted thread.')
        expect(forum_links.first).to eq('#')
      end

      it 'caps the forum activity at 10 entries' do
        8.times { |i| create(:discussion, user: poster, board: board, title: "Bulk #{i}", created_at: Time.utc(2022, 7, 15, 6, i)) }
        get '/'
        expect(forum_messages.length).to eq(10)
        expect(forum_messages.first).to eq('poster created the thread Bulk 7.')
      end
    end

    describe "today's awards, level ups, eliminations and seasonal leaderboard" do
      let!(:winner) { create(:user, name: 'winner') }
      let!(:loser) { create(:user, name: 'loser') }

      before do
        dad_badge = Badge.find(1)
        season_badge = Badge.where.not(id: 1).where(challenge_id: current_season.id).first
        create(:award, user: winner, badge: dad_badge, prestige: 2, date_received: today)
        create(:award, user: winner, badge: season_badge, prestige: 1, date_received: today)
        create(:award, user: loser, badge: season_badge, prestige: 1, date_received: today - 1)
        create(:participation, user: loser, challenge: dad_challenge, eliminated: true, score: 7,
                               start_date: today - 20, end_date: today - 1)
        create(:participation, user: winner, challenge: current_season, score: 12, active: true,
                               start_date: today - 20, end_date: nil)
        create(:participation, user: loser, challenge: current_season, score: 3, active: false,
                               start_date: today - 20, end_date: nil)
      end

      it 'renders the cards' do
        get '/'
        expect(response).to have_http_status(:ok)
        expect(page_text).to include("Today's Eliminations")
        expect(doc.at_css("img[alt='loser'][title='loser (Streak: 7)']")).to be_present
        expect(page_text).to include('Level Up - These users hit a new DAD milestone!')
        expect(doc.at_css("img[alt='winner'][title='winner - Level 2 (5 submissions)']")).to be_present
        expect(page_text).to include('1 Badge Awarded Today!')
        expect(page_text).to include('Summer Challenge 2022 Leaderboard')
        leaderboard = doc.css('table').find { |t| t.text.include?('Users') && t.text.include?('Score') }
        expect(leaderboard.css('td').map { |td| td.text.squish }.reject(&:empty?)).to eq(%w[12 3])
      end
    end

    describe 'logged in' do
      let(:user) { create(:user) }

      before { log_in_as(user) }

      it 'renders with no participations' do
        get '/'
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('data-submitted="-1"')
      end

      it 'lists active non-seasonal, non-DAD participations with deadline text' do
        streak = badged_challenge(name: 'Streak Thing', streak_based: true, postfrequency: 1,
                                  start_date: today - 5, end_date: today + 5)
        points = badged_challenge(name: 'Points Thing', streak_based: false, postfrequency: 1,
                                  start_date: today - 5, end_date: today + 5)
        nofreq = badged_challenge(name: 'Free Thing', postfrequency: 0,
                                  start_date: today - 5, end_date: today + 5)
        create(:participation, user: user, challenge: streak, active: true,
                               last_submission_date: today, next_submission_date: today + 1)
        create(:participation, user: user, challenge: points, active: true,
                               last_submission_date: today, next_submission_date: today + 1)
        create(:participation, user: user, challenge: nofreq, active: true,
                               last_submission_date: today, next_submission_date: today + 3)
        create(:participation, user: user, challenge: current_season, active: true,
                               last_submission_date: today, next_submission_date: today + 1)
        sub = create(:submission, user: user)
        create(:challenge_entry, user: user, challenge: points, submission: sub)

        get '/'
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Streak Thing Submit before the deadline to avoid elimination.')
        expect(page_text).to include('Current Deadline: Sat, 16 Jul 2022')
        expect(page_text).to include('Points Thing You have met the deadline, and your score has been, or will be incremented.')
        expect(page_text).to include('Safe Until: Sat, 16 Jul 2022')
        expect(page_text).to include('Free Thing No post frequency. Meet the submission count requirement by: Mon, 18 Jul 2022')
      end

      it 'reports DAD streak status from the DAD participation' do
        create(:participation, user: user, challenge: dad_challenge, active: true,
                               last_submission_date: today, next_submission_date: today + 2)
        get '/'
        expect(response.body).to include('data-submitted="0"', 'data-daysleft="2"')

        sub = create(:submission, user: user)
        create(:challenge_entry, user: user, challenge: dad_challenge, submission: sub)
        get '/'
        expect(response.body).to include('data-submitted="1"', 'data-daysleft="2"')
      end

      it 'offers cancellation when the account is marked for deletion' do
        user.update_retain_password(marked_for_deletion: true, deletion_date: today + 14)
        get '/'
        expect(response.body).to include('Your account will be deleted on 2022-07-29. Click here to cancel.')
      end
    end

    it 'shows challenges starting and ending today' do
      badged_challenge(name: 'Starts Today', start_date: today, end_date: today + 3)
      create(:challenge, name: 'Ends Today', start_date: today - 3, end_date: today)
      get '/'
      expect(page_text).to include('Starts Today has just begun.')
      expect(page_text).to include("Don't forget to submit if you're participating in this challenge!")
      expect(page_text).to include('Ends Today has just ended.')
      expect(page_text).to include('Upcoming Challenge')
    end

    it 'crashes when an active or upcoming challenge has no badge' do
      create(:challenge, name: 'Badgeless', start_date: today + 1, end_date: today + 5)
      # PINNED BUG: home.html.erb calls safe_badge_avatar(challenge.badges.first), which calls
      # nsfw_level on nil for any active/upcoming challenge that has no badge.
      expect { get '/' }.to raise_error(ActionView::Template::Error, /nsfw_level/)
    end
  end

  describe 'static pages' do
    it 'GET /about' do
      get '/about'
      expect(response).to have_http_status(:ok)
    end

    it 'GET /help' do
      get '/help'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('DAD Help Center')
      expect(page_text).to include('What is Do Art Daily?')
    end

    it 'GET /leaving_dad offers a Continue link for an http(s) URL' do
      get '/leaving_dad', params: { external_link: 'https://example.com/some/page?a=1' }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Hold on there! You are about to leave Do Art Daily!')
      expect(page_text).to include('https://example.com/some/page?a=1')
      expect(doc.css('a.btn-primary').map { |a| a['href'] }).to eq(['https://example.com/some/page?a=1'])
    end

    it 'GET /leaving_dad shows a malformed link as escaped text only' do
      get '/leaving_dad', params: { external_link: 'https://example.com/"><script>x</script>' }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('https://example.com/"><script>x</script>')
      expect(response.body).not_to include('<script>x</script>')
      expect(doc.css('a.btn-primary')).to be_empty
    end
  end

  describe 'GET /news' do
    it 'renders with patch notes present' do
      expect(PatchNote.count).to be > 0
      get '/news'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('The Dev Center is Coming!')
      expect(page_text).to include('Latest Announcement - the1banana (March 22, 2020)')
    end

    it 'crashes with no patch notes' do
      PatchEntry.delete_all
      PatchNote.delete_all
      # PINNED BUG: PagesController#news calls @latest_patch_note.id on nil when there are no patch notes.
      expect { get '/news' }.to raise_error(NoMethodError)
    end
  end

  describe 'GET /moderation' do
    it 'is forbidden when logged out' do
      get '/moderation'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("Oops! Las-tan says you're not allowed to do that!")
    end

    it 'is forbidden for a normal user' do
      log_in_as(create(:user))
      get '/moderation'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    context 'as a moderator' do
      let!(:mod) { moderator_user(name: 'modperson') }
      let!(:admin) { admin_user(name: 'adminperson') }
      let!(:newbie) { create(:user, name: 'newbie', approved: false) }
      let!(:prolific) { create(:user, name: 'prolific', approved: false) }
      let!(:approved_prolific) { create(:user, name: 'approvedprolific', approved: true) }
      let!(:doomed) { create(:user, name: 'doomed', approved: false, marked_for_death: true) }

      before do
        create(:submission, user: newbie, approved: false, title: 'Newbie Pic')
        create(:submission, user: newbie, approved: false, title: 'Deleted Newbie Pic', soft_deleted: true)
        create(:submission, user: doomed, approved: false, title: 'Doomed Pic')
        10.times { create(:submission, user: prolific, approved: true) }
        10.times { create(:submission, user: approved_prolific, approved: true) }
      end

      it 'lists roster, unapproved submissions and unapproved prolific users' do
        log_in_as(mod)
        get '/moderation'
        expect(response).to have_http_status(:ok)
        roster = doc.css('.card').find { |c| c.text.include?('Current Roster') }.text.squish
        expect(roster).to include('adminperson', 'modperson')
        subs = doc.css('.card').find { |c| c.at_css('.card-header')&.text&.include?('Unapproved Submissions') }.text.squish
        expect(subs).to include('Newbie Pic', 'newbie')
        expect(subs).not_to include('Deleted Newbie Pic')
        expect(subs).not_to include('Doomed Pic')
        users = doc.css('.card').find { |c| c.at_css('.card-header')&.text&.include?('Unapproved Users') }.text.squish
        expect(row_texts).to include('prolific 10')
        expect(users).not_to include('newbie')
        expect(users).not_to include('approvedprolific')
      end

      it 'shows empty states and is accessible to admins' do
        Submission.delete_all
        log_in_as(admin)
        get '/moderation'
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('Nothing left to review. Great work!')
        expect(page_text).to include('No users to review at this time.')
      end

      it 'renders moderator log entries for users, houses and discussions' do
        house = create(:house, house_name: 'Logged House')
        board = create(:board)
        discussion = create(:discussion, board: board, title: 'Logged Thread')
        ModeratorLog.create!(user: mod, target: newbie, action: 'did a user thing', reason: 'r1')
        ModeratorLog.create!(user: mod, target: house, action: 'did a house thing', reason: 'r2')
        ModeratorLog.create!(user: mod, target: discussion, action: 'did a thread thing', reason: 'r3')
        log_in_as(mod)
        get '/moderation'
        expect(response).to have_http_status(:ok)
        expect(row_texts).to include("modperson User ##{newbie.id} did a user thing r1 2022-07-15 12:00:00 UTC")
        expect(row_texts).to include("modperson House ##{house.id} did a house thing r2 2022-07-15 12:00:00 UTC")
        expect(row_texts).to include("modperson Discussion ##{discussion.id} did a thread thing r3 2022-07-15 12:00:00 UTC")
        expect(doc.css('a').map { |a| a['href'] }).to include('/houses?date=2022-07-01', "/forums/threads/#{discussion.id}")
      end
    end
  end
end
