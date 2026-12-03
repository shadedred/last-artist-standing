# frozen_string_literal: true

# Characterization request specs for ChallengesController (index/show/entries/
# new/create/edit/update/destroy/mod_action). Time is frozen at 2022-07-15 12:00 UTC.
RSpec.describe 'Challenges' do
  def d(month, day, year = 2022)
    Date.new(year, month, day)
  end

  def user_challenge!(creator: create(:user), start: d(7, 25), finish: d(8, 25), postfrequency: 1,
                      streak_based: false, name: nil, required_score: 2, **attrs)
    challenge = Challenge.create!(name: name || "Custom #{SecureRandom.hex(3)}", description: 'A custom challenge.',
                                  start_date: start, end_date: finish, postfrequency: postfrequency,
                                  streak_based: streak_based, nsfw_level: 1, creator_id: creator.id, **attrs)
    badge = Badge.create!(name: "#{challenge.name} Badge", direct_image: 'https://example.com/b.png',
                          challenge_id: challenge.id)
    BadgeMap.create!(badge_id: badge.id, challenge_id: challenge.id, required_score: required_score,
                     prestige: 1, description: 'Badge level 1')
    challenge
  end

  def challenge_rows
    Nokogiri::HTML(response.body).css('table.table tbody tr').map do |tr|
      tds = tr.css('td').map { |td| td.text.squish }
      [tds[2], tds[3]]
    end
  end

  def submission_at(user, at, challenge_ids = [1])
    submission = create(:submission, user: user, created_at: at, updated_at: at)
    challenge_ids.each do |cid|
      ChallengeEntry.create!(challenge_id: cid, submission_id: submission.id, user_id: user.id,
                             created_at: at, updated_at: at)
    end
    submission
  end

  def creator_user(**attrs)
    create(:user, highest_level: 4, **attrs)
  end

  def create_params(challenge: {}, badge: {}, badge_map: {})
    {
      challenge: { name: 'My Challenge', description: 'Draw things.', nsfw_level: '1',
                   start_date: '2022-07-22', end_date: '2022-08-22', streak_based: '0',
                   postfrequency: '1' }.merge(challenge),
      badge: { name: 'My Badge', avatar: png_upload }.merge(badge),
      badge_map: { required_score: '5', prestige: '1', description: 'Did it.' }.merge(badge_map)
    }
  end

  describe 'GET /challenges' do
    it 'lists active, upcoming and completed site challenges in order' do
      get '/challenges'
      expect(response).to have_http_status(:ok)
      rows = challenge_rows
      expect(rows.first(3)).to eq([['Do Art Daily', 'Active'], ['Summer Challenge 2022', 'Active'],
                                   ['Autumn Challenge 2022', 'Upcoming']])
      completed = rows.drop(3)
      expect(completed.size).to eq(17)
      expect(completed.map(&:last).uniq).to eq(['Completed'])
      expect(completed.first.first).to eq('Spring Challenge 2022')
      expect(completed.last.first).to eq('Spring Challenge 2018')
      expect(page_text).to include('Site Challenge')
    end

    it 'buckets user challenges by date and hides soft-deleted ones from non-moderators' do
      creator = create(:user, name: 'maker')
      active = user_challenge!(creator: creator, start: d(7, 10), finish: d(7, 16), name: 'Active One')
      upcoming = user_challenge!(creator: creator, start: d(7, 16), finish: d(7, 30), name: 'Upcoming One')
      ended = user_challenge!(creator: creator, start: d(7, 1), finish: d(7, 15), name: 'Ended One')
      user_challenge!(creator: creator, start: d(7, 20), finish: d(7, 30), name: 'Hidden One',
                      soft_deleted: true)

      get '/challenges'
      rows = challenge_rows.to_h
      expect(rows[active.name]).to eq('Active')
      expect(rows[upcoming.name]).to eq('Upcoming')
      expect(rows[ended.name]).to eq('Completed') # end dates are exclusive
      expect(rows).not_to have_key('Hidden One')
      expect(page_text).to include('maker')

      log_in_as(moderator_user)
      get '/challenges'
      expect(challenge_rows.to_h['Hidden One']).to eq('Upcoming')
      expect(response.body).to include('background-color: #F0A0A0;')
    end

    it 'shows edit and delete buttons for the creator of an upcoming challenge' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      log_in_as(creator)
      get '/challenges'
      expect(response.body).to include("/challenges/#{challenge.id}/edit")
      expect(response.body).to include('data-method="delete"')
    end
  end

  describe 'GET /challenges/:id' do
    it 'renders DAD for a visitor' do
      get '/challenges/1'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Do Art Daily', 'Current Participant List',
                                   'You are not participating in this challenge.', 'Post Frequency')
      expect(page_text).not_to include('Join Challenge')
    end

    it "lists DAD's active participants and last week's eliminations" do
      alice = create(:user, name: 'alice', dad_frequency: 2)
      bob = create(:user, name: 'bob', dad_frequency: 1)
      Participation.create!(user: alice, challenge_id: 1, active: true, score: 3, start_date: d(7, 1))
      Participation.create!(user: bob, challenge_id: 1, active: true, score: 9, start_date: d(7, 1))
      recent = create(:user, name: 'recent-loser')
      Participation.create!(user: recent, challenge_id: 1, active: false, eliminated: true, score: 2,
                            start_date: d(7, 1), end_date: d(7, 8))
      old = create(:user, name: 'old-loser')
      Participation.create!(user: old, challenge_id: 1, active: false, eliminated: true, score: 2,
                            start_date: d(7, 1), end_date: d(7, 7))

      get '/challenges/1'
      text = page_text
      expect(text).to include("Last Week's Eliminations", 'recent-loser')
      expect(text).not_to include('old-loser')
      expect(text.index('bob')).to be < text.index('alice') # ordered by score DESC
      expect(text).to include('Every Other Day')
    end

    it 'shows the signed-in participation state for DAD' do
      user = create(:user, dad_frequency: 1)
      Participation.create!(user: user, challenge_id: 1, active: true, score: 1, start_date: d(7, 14))
      log_in_as(user)
      get '/challenges/1'
      expect(page_text).to include('You are participating in this challenge, and have earned a badge for your efforts!')
    end

    context 'when the challenge has not started yet' do
      let(:challenge) { user_challenge!(start: d(7, 25)) }

      it 'joins via ?join=1 creating an inactive participation (idempotent)' do
        user = create(:user)
        log_in_as(user)
        get "/challenges/#{challenge.id}", params: { join: 1 }
        expect(response).to have_http_status(:ok)
        expect(page_text).to include('You have signed up for this challenge!', 'Leave Challenge')
        get "/challenges/#{challenge.id}", params: { join: 1 }
        parts = Participation.where(user_id: user.id, challenge_id: challenge.id)
        expect(parts.count).to eq(1)
        expect(parts.first).to have_attributes(active: nil, score: 0, start_date: d(7, 25), end_date: nil,
                                               processed: nil, last_submission_date: nil)
      end

      it 'leaves via ?leave=1 destroying the participation' do
        user = create(:user)
        log_in_as(user)
        get "/challenges/#{challenge.id}", params: { join: 1 }
        get "/challenges/#{challenge.id}", params: { leave: 1 }
        expect(response).to have_http_status(:ok)
        expect(Participation.where(user_id: user.id)).to be_empty
        expect(page_text).to include('You have not signed up for this challenge.', 'Join Challenge')
      end

      it 'raises when a visitor tries to join' do
        # PINNED BUG: show calls current_user.id without a login check -> NoMethodError.
        expect { get "/challenges/#{challenge.id}", params: { join: 1 } }.to raise_error(NoMethodError)
      end

      it 'raises when a visitor tries to leave' do
        # PINNED BUG: show calls current_user.id without a login check -> NoMethodError.
        expect { get "/challenges/#{challenge.id}", params: { leave: 1 } }.to raise_error(NoMethodError)
      end

      it 'renders the banned page for banned users but still joins them' do
        user = create(:user)
        create(:site_ban, user: user, expiration: d(8, 1))
        log_in_as(user)
        get "/challenges/#{challenge.id}", params: { join: 1 }
        expect(response).to have_http_status(:forbidden)
        expect(page_text).to include('You cannot take this action now.')
        # PINNED BUG: the banned render does not stop the action; the participation is created.
        expect(Participation.where(user_id: user.id, challenge_id: challenge.id).count).to eq(1)
      end

      it 'lists all (inactive) participants' do
        joiner = create(:user, name: 'joiner')
        Participation.create!(user: joiner, challenge: challenge, score: 0, start_date: challenge.start_date)
        get "/challenges/#{challenge.id}"
        expect(page_text).to include('joiner')
      end
    end

    it 'ignores join/leave once the challenge has started' do
      challenge = user_challenge!(start: d(7, 15), finish: d(7, 30))
      user = create(:user)
      log_in_as(user)
      get "/challenges/#{challenge.id}", params: { join: 1 }
      expect(response).to have_http_status(:ok)
      expect(Participation.where(user_id: user.id)).to be_empty
    end

    it 'lists only active participants of a running challenge and the eliminated ones for streak challenges' do
      challenge = user_challenge!(start: d(7, 10), finish: d(7, 30), streak_based: true)
      Participation.create!(user: create(:user, name: 'still-in'), challenge: challenge, active: true,
                            score: 4, start_date: d(7, 10), end_date: d(7, 30))
      Participation.create!(user: create(:user, name: 'knocked-out'), challenge: challenge, active: false,
                            eliminated: true, score: 1, start_date: d(7, 10), end_date: d(7, 12))
      get "/challenges/#{challenge.id}"
      text = page_text
      expect(text).to include('still-in', 'knocked-out', 'Eliminated', 'Eliminated?')
    end

    it 'lists every participant of a completed challenge' do
      challenge = user_challenge!(start: d(7, 1), finish: d(7, 10))
      Participation.create!(user: create(:user, name: 'finisher'), challenge: challenge, active: false,
                            eliminated: false, score: 5, start_date: d(7, 1), end_date: d(7, 10))
      get "/challenges/#{challenge.id}"
      expect(page_text).to include('finisher', 'You did not participate in this challenge.')
    end

    it 'hides soft-deleted challenges from non-moderators' do
      challenge = user_challenge!(soft_deleted: true)
      get "/challenges/#{challenge.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('Oops! This challenge was hidden by moderation.')

      mod = moderator_user(name: 'modname')
      challenge.update!(soft_deleted_by: mod.id)
      log_in_as(mod)
      get "/challenges/#{challenge.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Soft Deleted by modname', 'Moderation')
    end

    it 'raises for a challenge without a badge map' do
      challenge = Challenge.create!(name: 'No Badge', description: 'x', start_date: d(7, 25),
                                    end_date: d(8, 1), postfrequency: 1, nsfw_level: 1)
      # PINNED BUG: set_challenge does Badge.find(@badge_map.badge_id) with a nil badge map.
      expect { get "/challenges/#{challenge.id}" }.to raise_error(NoMethodError)
    end

    it 'raises RecordNotFound for an unknown id' do
      expect { get '/challenges/999999' }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'GET /challenges/:id/entries' do
    it 'shows an empty state' do
      get '/challenges/1/entries'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('No entries made yet!')
    end

    it 'paginates 25 entries per page, newest entry first' do
      artist = create(:user, name: 'painter')
      subs = (1..27).map { |i| submission_at(artist, Time.utc(2022, 7, 1) + i.hours) }
      get '/challenges/1/entries'
      expect(response).to have_http_status(:ok)
      doc = Nokogiri::HTML(response.body)
      links = doc.css('ul.submissionrow a.submissionThumbnail').map { |a| a['href'] }
      expect(links.size).to eq(25)
      expect(links.first).to eq("/submissions/#{subs.last.id}")
      expect(page_text).to include('Displaying Submission 1 - 25 of 27 in total')
      expect(doc.css('.digg_pagination').size).to eq(2)

      get '/challenges/1/entries', params: { page: 2 }
      doc = Nokogiri::HTML(response.body)
      links = doc.css('ul.submissionrow a.submissionThumbnail').map { |a| a['href'] }
      expect(links).to eq(subs.first(2).reverse.map { |s| "/submissions/#{s.id}" })
      expect(page_text).to include('Displaying Submission 26 - 27 of 27 in total')
    end

    it 'hides soft-deleted and unapproved entries from other users but not from moderators' do
      artist = create(:user)
      visible = submission_at(artist, Time.utc(2022, 7, 14, 10))
      deleted = submission_at(artist, Time.utc(2022, 7, 14, 11))
      deleted.update_column(:soft_deleted, true)
      unapproved = submission_at(artist, Time.utc(2022, 7, 14, 12))
      unapproved.update_column(:approved, false)

      get '/challenges/1/entries'
      expect(response.body).to include("/submissions/#{visible.id}")
      expect(response.body).not_to include("/submissions/#{deleted.id}\"")
      expect(response.body).not_to include("/submissions/#{unapproved.id}\"")

      log_in_as(artist)
      get '/challenges/1/entries'
      expect(response.body).to include("/submissions/#{unapproved.id}\"")
      expect(response.body).not_to include("/submissions/#{deleted.id}\"")
    end

    it 'shows moderators soft-deleted and unapproved entries' do
      artist = create(:user)
      deleted = submission_at(artist, Time.utc(2022, 7, 14, 11))
      deleted.update_column(:soft_deleted, true)
      unapproved = submission_at(artist, Time.utc(2022, 7, 14, 12))
      unapproved.update_column(:approved, false)
      log_in_as(moderator_user)
      get '/challenges/1/entries'
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/submissions/#{deleted.id}\"", "/submissions/#{unapproved.id}\"")
      expect(response.body).to include('softDeleted', 'unapproved')
    end
  end

  describe 'GET /challenges/new' do
    it 'requires login' do
      get '/challenges/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'requires a verified account' do
      log_in_as(create(:user, verified: false, highest_level: 4))
      get '/challenges/new'
      expect(response).to have_http_status(:forbidden)
    end

    it 'explains the level 4 requirement' do
      log_in_as(create(:user, highest_level: 3))
      get '/challenges/new'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("Can't Create Challenge",
                                   'You must have achieved DAD level 4 before you can make a challenge.')
    end

    it 'shows the form at level 4' do
      log_in_as(creator_user)
      get '/challenges/new'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Create New Challenge', 'Challenge Badge')
    end

    it 'blocks a third active or upcoming challenge' do
      creator = creator_user
      user_challenge!(creator: creator)
      user_challenge!(creator: creator, start: d(7, 1), finish: d(7, 16))
      log_in_as(creator)
      get '/challenges/new'
      expect(page_text).to include('You have already created 2 active or upcoming challenges.')
    end

    it 'blocks banned users' do
      user = creator_user
      create(:site_ban, user: user)
      log_in_as(user)
      get '/challenges/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('You cannot take this action now.')
    end
  end

  describe 'POST /challenges' do
    it 'creates the challenge, badge and badge map and notifies recent submitters' do
      creator = creator_user(name: 'maker')
      submission_at(creator, Time.utc(2022, 7, 10))
      recent = create(:user)
      submission_at(recent, Time.utc(2022, 7, 1, 0, 0, 0))
      stale = create(:user)
      submission_at(stale, Time.utc(2022, 6, 30, 23, 59, 59))
      log_in_as(creator)

      expect { post '/challenges', params: create_params }
        .to change(Challenge, :count).by(1).and change(Badge, :count).by(1).and change(BadgeMap, :count).by(1)
      challenge = Challenge.order(:id).last
      expect(response).to redirect_to("/challenges/#{challenge.id}")
      expect(challenge).to have_attributes(name: 'My Challenge', creator_id: creator.id, start_date: d(7, 22),
                                           end_date: d(8, 22), postfrequency: 1, streak_based: false,
                                           nsfw_level: 1, is_site_challenge: false, seasonal: false,
                                           soft_deleted: false)
      badge = Badge.find_by!(name: 'My Badge')
      expect(badge).to have_attributes(challenge_id: challenge.id, nsfw_level: 1)
      expect(badge.avatar).to be_present
      expect(BadgeMap.find_by!(challenge_id: challenge.id))
        .to have_attributes(badge_id: badge.id, required_score: 5, prestige: 1, description: 'Did it.')

      notes = Notification.where(source_type: 'Challenge', source_id: challenge.id)
      expect(notes.pluck(:user_id)).to eq([recent.id])
      expect(notes.first).to have_attributes(
        body: 'My Challenge has been created by maker. Check it out, and consider signing up!',
        url: "/challenges/#{challenge.id}"
      )

      follow_redirect!
      expect(page_text).to include('My Challenge', 'My Badge', 'You have not signed up for this challenge.')
    end

    it 'copies the challenge nsfw level onto the badge' do
      log_in_as(creator_user)
      post '/challenges', params: create_params(challenge: { nsfw_level: '3' })
      expect(Badge.find_by!(name: 'My Badge').nsfw_level).to eq(3)
    end

    it 'accepts a start date exactly 7 days out' do
      log_in_as(creator_user)
      post '/challenges', params: create_params
      expect(response).to have_http_status(:redirect)
    end

    it 'rejects a start date less than a week out' do
      log_in_as(creator_user)
      expect { post '/challenges', params: create_params(challenge: { start_date: '2022-07-21' }) }
        .not_to change(Challenge, :count)
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('should be at least a week out from today')
    end

    it 'rejects streak-based challenges without a post frequency' do
      log_in_as(creator_user)
      post '/challenges', params: create_params(challenge: { streak_based: '1', postfrequency: '0' })
      expect(Challenge.where(name: 'My Challenge')).to be_empty
      expect(page_text).to include("Streak based challenges cannot have a post frequency of 'None'.")
    end

    it 'rejects an unachievable required score and accepts the maximum' do
      log_in_as(creator_user)
      params = create_params(challenge: { end_date: '2022-08-01', postfrequency: '2' },
                             badge_map: { required_score: '6' })
      post '/challenges', params: params
      expect(Challenge.where(name: 'My Challenge')).to be_empty
      expect(page_text).to include('Required score is impossible to achieve within the dates and post ' \
                                   'frequency specified (only 5 submissions possible).')

      post '/challenges', params: create_params(challenge: { end_date: '2022-08-01', postfrequency: '2' },
                                                badge_map: { required_score: '5' })
      expect(response).to have_http_status(:redirect)
    end

    it 'does not bound the required score when the post frequency is None' do
      log_in_as(creator_user)
      post '/challenges', params: create_params(challenge: { postfrequency: '0' },
                                                badge_map: { required_score: '1000' })
      expect(response).to have_http_status(:redirect)
    end

    it 'requires a badge image' do
      log_in_as(creator_user)
      post '/challenges', params: create_params(badge: { avatar: nil })
      expect(Challenge.where(name: 'My Challenge')).to be_empty
      expect(page_text).to include('Avatar should be provided for the badge.')
    end

    it 'rejects a duplicate challenge name (case-insensitive)' do
      log_in_as(creator_user)
      post '/challenges', params: create_params(challenge: { name: 'do art daily' })
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Name has already been taken')
    end

    it 'lets users below level 4 create challenges anyway' do
      user = create(:user, highest_level: 0)
      log_in_as(user)
      # PINNED BUG: `return unless current_user.can_make_challenges` tests an Array
      # ([false, msg] is truthy), so the level gate is not enforced on create.
      post '/challenges', params: create_params
      expect(response).to have_http_status(:redirect)
      expect(Challenge.find_by!(name: 'My Challenge').creator_id).to eq(user.id)
    end

    it 'lets users exceed the 2 concurrent challenge limit' do
      creator = creator_user
      user_challenge!(creator: creator)
      user_challenge!(creator: creator)
      log_in_as(creator)
      # PINNED BUG: same truthy-Array gate; the MAX_CONCURRENT_CHALLENGES limit is view-only.
      post '/challenges', params: create_params
      expect(Challenge.where(creator_id: creator.id).count).to eq(3)
    end

    it 'requires login' do
      post '/challenges', params: create_params
      expect(response).to have_http_status(:forbidden)
      expect(Challenge.where(name: 'My Challenge')).to be_empty
    end
  end

  describe 'GET /challenges/:id/edit' do
    it 'renders the full edit form for the creator before the start' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      log_in_as(creator)
      get "/challenges/#{challenge.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Edit Challenge Details')
      expect(response.body).to include('challenge[start_date(1i)]')
    end

    it 'renders the partial edit form once started' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator, start: d(7, 10), finish: d(7, 30))
      log_in_as(creator)
      get "/challenges/#{challenge.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Edit Challenge Details', 'July 10, 2022')
      expect(response.body).not_to include('challenge[start_date(1i)]')
    end

    it 'shows a locked notice once completed' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator, start: d(7, 1), finish: d(7, 15))
      log_in_as(creator)
      get "/challenges/#{challenge.id}/edit"
      expect(page_text).to include('Locked', 'This challenge has been completed.')
    end

    it 'is forbidden to others and visitors' do
      challenge = user_challenge!
      get "/challenges/#{challenge.id}/edit"
      expect(response).to have_http_status(:forbidden)
      log_in_as(create(:user))
      get "/challenges/#{challenge.id}/edit"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end
  end

  describe 'PATCH /challenges/:id' do
    def update_params(challenge: {}, badge: {}, badge_map: {})
      {
        challenge: { name: 'Renamed', description: 'New description', nsfw_level: '2',
                     start_date: '2022-07-26', end_date: '2022-08-26', streak_based: '1',
                     postfrequency: '2' }.merge(challenge),
        badge: { name: 'Renamed Badge' }.merge(badge),
        badge_map: { required_score: '3', prestige: '2', description: 'Updated' }.merge(badge_map)
      }
    end

    it 'updates an upcoming challenge and moves participation dates' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      part = Participation.create!(user: create(:user), challenge: challenge, score: 0, start_date: challenge.start_date)
      log_in_as(creator)
      patch "/challenges/#{challenge.id}", params: update_params
      expect(response).to redirect_to("/challenges/#{challenge.id}")
      expect(challenge.reload).to have_attributes(name: 'Renamed', description: 'New description', nsfw_level: 2,
                                                  start_date: d(7, 26), end_date: d(8, 26), streak_based: true,
                                                  postfrequency: 2)
      badge = Badge.find_by!(challenge_id: challenge.id)
      expect(badge).to have_attributes(name: 'Renamed Badge', nsfw_level: 2)
      expect(BadgeMap.find_by!(challenge_id: challenge.id))
        .to have_attributes(required_score: 3, prestige: 2, description: 'Updated')
      expect(part.reload).to have_attributes(start_date: d(7, 26), end_date: d(8, 26))
    end

    it 'rejects moving the start date within a week' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      log_in_as(creator)
      patch "/challenges/#{challenge.id}", params: update_params(challenge: { start_date: '2022-07-20' })
      expect(response).to have_http_status(:ok)
      expect(challenge.reload.name).not_to eq('Renamed')
    end

    it 'rejects an unachievable required score' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      log_in_as(creator)
      patch "/challenges/#{challenge.id}", params: update_params(badge_map: { required_score: '100' })
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Required score is impossible to achieve')
      expect(challenge.reload.name).not_to eq('Renamed')
    end

    it 'wipes participation dates when a started challenge is edited through the partial form' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator, start: d(7, 10), finish: d(7, 30))
      part = Participation.create!(user: create(:user), challenge: challenge, active: true, score: 2,
                                   start_date: d(7, 10), end_date: d(7, 30))
      log_in_as(creator)
      patch "/challenges/#{challenge.id}", params: {
        challenge: { name: 'Renamed Live', description: 'desc' },
        badge: { name: 'Live Badge' }, badge_map: { description: 'still level 1' }
      }
      expect(response).to redirect_to("/challenges/#{challenge.id}")
      expect(challenge.reload).to have_attributes(name: 'Renamed Live', start_date: d(7, 10), end_date: d(7, 30))
      # PINNED BUG: update_all uses the (absent) submitted dates, nulling participations' dates.
      expect(part.reload).to have_attributes(start_date: nil, end_date: nil)
    end

    it 'is forbidden to non-owners' do
      challenge = user_challenge!
      log_in_as(create(:user))
      patch "/challenges/#{challenge.id}", params: update_params
      expect(response).to have_http_status(:forbidden)
      expect(challenge.reload.name).not_to eq('Renamed')
    end
  end

  describe 'DELETE /challenges/:id' do
    it 'deletes an upcoming challenge with its badge, badge maps and participations' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator)
      Participation.create!(user: create(:user), challenge: challenge, score: 0, start_date: challenge.start_date)
      log_in_as(creator)
      delete "/challenges/#{challenge.id}"
      expect(response).to redirect_to('/challenges')
      expect(Challenge.exists?(challenge.id)).to eq(false)
      expect(BadgeMap.where(challenge_id: challenge.id)).to be_empty
      expect(Badge.where(challenge_id: challenge.id)).to be_empty
      expect(Participation.where(challenge_id: challenge.id)).to be_empty
    end

    it 'silently refuses once the challenge has started' do
      creator = create(:user)
      challenge = user_challenge!(creator: creator, start: d(7, 15), finish: d(7, 30))
      log_in_as(creator)
      delete "/challenges/#{challenge.id}"
      expect(response).to have_http_status(:no_content)
      expect(Challenge.exists?(challenge.id)).to eq(true)
    end

    it 'is forbidden to non-owners' do
      challenge = user_challenge!
      log_in_as(create(:user))
      delete "/challenges/#{challenge.id}"
      expect(response).to have_http_status(:forbidden)
      expect(Challenge.exists?(challenge.id)).to eq(true)
    end
  end

  describe 'POST /challenges/:id/mod_action' do
    let(:creator) { create(:user, name: 'maker') }
    let(:challenge) { user_challenge!(creator: creator, name: 'Spicy') }

    it 'toggles soft deletion with a moderator log' do
      mod = moderator_user(name: 'mod1')
      log_in_as(mod)
      post "/challenges/#{challenge.id}/mod_action", params: { reason: 'spam', toggle_soft_delete: '' }
      expect(response).to redirect_to("/challenges/#{challenge.id}")
      expect(challenge.reload).to have_attributes(soft_deleted: true, soft_deleted_by: mod.id)
      log = ModeratorLog.last
      expect(log).to have_attributes(user_id: mod.id, target_type: 'Challenge', target_id: challenge.id,
                                     action: 'mod1 has soft deleted Spicy by maker.', reason: 'spam')

      post "/challenges/#{challenge.id}/mod_action", params: { reason: 'oops', toggle_soft_delete: '' }
      expect(challenge.reload).to have_attributes(soft_deleted: false, soft_deleted_by: mod.id)
      expect(ModeratorLog.last.action).to eq('mod1 has reverted soft deletion on Spicy by maker.')
    end

    it 'changes the content level' do
      log_in_as(admin_user(name: 'boss'))
      post "/challenges/#{challenge.id}/mod_action", params: { reason: 'lewd', change_nsfw: '3' }
      expect(challenge.reload.nsfw_level).to eq(3)
      expect(ModeratorLog.last.action).to eq('boss has changed the content level of Spicy by maker to Explicit.')
    end

    it 'does nothing without a reason' do
      log_in_as(moderator_user)
      post "/challenges/#{challenge.id}/mod_action", params: { reason: '', toggle_soft_delete: '' }
      expect(response).to redirect_to("/challenges/#{challenge.id}")
      expect(challenge.reload.soft_deleted).to eq(false)
      expect(ModeratorLog.count).to eq(0)
    end

    it 'does nothing to DAD or seasonal challenges' do
      log_in_as(moderator_user)
      post '/challenges/1/mod_action', params: { reason: 'x', toggle_soft_delete: '' }
      expect(response).to redirect_to('/challenges/1')
      post "/challenges/#{current_season.id}/mod_action", params: { reason: 'x', change_nsfw: '3' }
      expect(dad_challenge.reload.soft_deleted).to eq(false)
      expect(current_season.nsfw_level).to eq(1)
      expect(ModeratorLog.count).to eq(0)
    end

    it 'is forbidden to regular users and visitors' do
      post "/challenges/#{challenge.id}/mod_action", params: { reason: 'x', toggle_soft_delete: '' }
      expect(response).to have_http_status(:forbidden)
      log_in_as(create(:user))
      post "/challenges/#{challenge.id}/mod_action", params: { reason: 'x', toggle_soft_delete: '' }
      expect(response).to have_http_status(:forbidden)
      expect(challenge.reload.soft_deleted).to eq(false)
    end
  end
end
