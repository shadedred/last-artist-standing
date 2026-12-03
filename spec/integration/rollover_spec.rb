# frozen_string_literal: true

# Characterization specs for `rake dad_tasks:rollover_script` (lib/tasks/dad_tasks.rake).
#
# The rollover processes the day stored in SiteStatus.first.current_rollover
# ("yesterday") and advances it by one day ("today"). The harness seeds
# current_rollover = 2022-07-15 and freezes time at 2022-07-15 12:00 UTC, so
# the first real rollover happens once we travel to just after midnight of
# 2022-07-16.
#
# NOTE: these specs use the non-block form of travel_to because Rails 6.1
# forbids nesting a block travel_to inside the harness's block travel_to.
RSpec.describe 'dad_tasks:rollover_script' do
  def d(month, day, year = 2022)
    Date.new(year, month, day)
  end

  def quietly
    original = $stdout
    $stdout = StringIO.new
    yield
  ensure
    $stdout = original
  end

  def rollover!
    quietly { run_task('dad_tasks:rollover_script') }
  end

  # Travels to 00:05 UTC of the day after `date` and runs the rollover once.
  def process_day!(date)
    travel_to(Time.utc(date.year, date.month, date.day) + 1.day + 5.minutes)
    rollover!
  end

  def set_rollover(date)
    SiteStatus.first.update!(current_rollover: date)
  end

  def current_rollover
    SiteStatus.first.reload.current_rollover
  end

  # Mirrors what POST /submissions does: one Submission plus ChallengeEntry rows
  # (DAD + season by default), all stamped with the same created_at.
  def submit!(user, at, challenge_ids = nil)
    challenge_ids ||= [1, current_season.id]
    submission = create(:submission, user: user, created_at: at, updated_at: at)
    challenge_ids.each do |cid|
      ChallengeEntry.create!(challenge_id: cid, submission_id: submission.id, user_id: user.id,
                             created_at: at, updated_at: at)
    end
    submission
  end

  def artist(**attrs)
    create(:user, dad_frequency: 1, **attrs)
  end

  def participation!(user, challenge_id, score:, last:, next_date:, processed:, submitted: false,
                     start: nil, active: true)
    Participation.create!(user_id: user.id, challenge_id: challenge_id, active: active,
                          eliminated: false, score: score, start_date: start || last,
                          last_submission_date: last, next_submission_date: next_date,
                          processed: processed, submitted: submitted)
  end

  def dad_part(user)
    Participation.where(user_id: user.id, challenge_id: 1).order(:id).last
  end

  def season_part(user, season = current_season)
    Participation.where(user_id: user.id, challenge_id: season.id).order(:id).last
  end

  def custom_challenge!(start:, finish:, postfrequency: 1, streak_based: false, maps: [[2, 1]])
    creator = create(:user)
    challenge = Challenge.create!(name: "Custom #{SecureRandom.hex(3)}", description: 'Custom.',
                                  start_date: start, end_date: finish, postfrequency: postfrequency,
                                  streak_based: streak_based, nsfw_level: 1, creator_id: creator.id)
    badge = Badge.create!(name: "Badge #{SecureRandom.hex(3)}", direct_image: 'https://example.com/b.png',
                          challenge_id: challenge.id)
    maps.each do |required, prestige|
      BadgeMap.create!(badge_id: badge.id, challenge_id: challenge.id, required_score: required,
                       prestige: prestige, description: "Level #{prestige}")
    end
    challenge
  end

  describe 'guard against processing a day that is not over' do
    it 'raises LocalJumpError when current_rollover is today' do
      # PINNED BUG: `return if yesterday >= Time.now.utc.to_date` inside a rake task block
      # raises LocalJumpError (unexpected return) instead of exiting quietly.
      expect { rollover! }.to raise_error(LocalJumpError)
      expect(current_rollover).to eq(d(7, 15))
    end

    it 'raises LocalJumpError when current_rollover is in the future' do
      set_rollover(d(7, 20))
      # PINNED BUG: same `return` inside a rake block -> LocalJumpError.
      expect { rollover! }.to raise_error(LocalJumpError)
      expect(current_rollover).to eq(d(7, 20))
    end

    it 'does nothing else before raising (no participations are created)' do
      user = artist
      submit!(user, Time.utc(2022, 7, 15, 9))
      # PINNED BUG: early `return` -> LocalJumpError.
      expect { rollover! }.to raise_error(LocalJumpError)
      expect(Participation.count).to eq(0)
    end

    it 'advances exactly one day, then refuses to run again on the same night' do
      process_day!(d(7, 15))
      expect(current_rollover).to eq(d(7, 16))
      # PINNED BUG: second run the same night -> LocalJumpError from `return`.
      expect { rollover! }.to raise_error(LocalJumpError)
      expect(current_rollover).to eq(d(7, 16))
    end

    it 'only runs once the processed UTC day has ended' do
      travel_to(Time.utc(2022, 7, 15, 23, 59, 59))
      # PINNED BUG: `return` -> LocalJumpError.
      expect { rollover! }.to raise_error(LocalJumpError)
      travel_to(Time.utc(2022, 7, 16, 0, 0, 0))
      rollover!
      expect(current_rollover).to eq(d(7, 16))
    end
  end

  describe 'step 1: creating DAD and seasonal participations' do
    it 'creates DAD + season participations for users who made a DAD entry yesterday' do
      user = artist
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))

      expect(Participation.where(user_id: user.id).count).to eq(2)
      dad = dad_part(user)
      expect(dad).to have_attributes(active: true, eliminated: false, score: 1, submitted: false,
                                     start_date: d(7, 15), end_date: nil,
                                     last_submission_date: d(7, 16), next_submission_date: d(7, 17),
                                     processed: d(7, 15))
      season = season_part(user)
      expect(season.challenge.name).to eq('Summer Challenge 2022')
      expect(season).to have_attributes(active: true, eliminated: false, score: 1, submitted: false,
                                        start_date: d(7, 15), end_date: nil,
                                        last_submission_date: d(7, 16), next_submission_date: d(7, 17),
                                        processed: d(7, 15))
      expect(current_rollover).to eq(d(7, 16))
    end

    it 'counts entries from 00:00:00 to 23:59:59 UTC of the processed day only' do
      early = artist
      late = artist
      too_early = artist
      too_late = artist
      submit!(early, Time.utc(2022, 7, 15, 0, 0, 0))
      submit!(late, Time.utc(2022, 7, 15, 23, 59, 59))
      submit!(too_early, Time.utc(2022, 7, 14, 23, 59, 59))
      submit!(too_late, Time.utc(2022, 7, 16, 0, 0, 1))
      process_day!(d(7, 15))

      expect(dad_part(early)).to be_present
      expect(dad_part(late)).to be_present
      expect(dad_part(too_early)).to be_nil
      expect(dad_part(too_late)).to be_nil
    end

    it 'only looks at DAD entries; a season-only entry creates nothing' do
      user = artist
      submit!(user, Time.utc(2022, 7, 15, 10), [current_season.id])
      process_day!(d(7, 15))
      expect(Participation.where(user_id: user.id)).to be_empty
    end

    it 'does not duplicate existing active participations' do
      user = artist
      participation!(user, 1, score: 3, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14))
      participation!(user, current_season.id, score: 3, last: d(7, 15), next_date: d(7, 16),
                                              processed: d(7, 14))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(Participation.where(user_id: user.id, challenge_id: 1).count).to eq(1)
      expect(Participation.where(user_id: user.id, challenge_id: current_season.id).count).to eq(1)
      expect(dad_part(user).score).to eq(4)
      expect(season_part(user).score).to eq(4)
    end

    it 'creates only the missing participation when one of the two exists' do
      user = artist
      participation!(user, 1, score: 3, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(Participation.where(user_id: user.id, challenge_id: 1).count).to eq(1)
      expect(season_part(user)).to have_attributes(score: 1, start_date: d(7, 15))
    end

    it 'crashes when the processed day is not inside any seasonal challenge' do
      # 2022-12-21 is the (exclusive) end of the last season in db/data/challenges.yaml.
      set_rollover(d(12, 21))
      user = artist
      submit!(user, Time.utc(2022, 12, 21, 10), [1])
      travel_to(Time.utc(2022, 12, 22, 0, 5))
      # PINNED BUG: seasonal_challenge is nil when no season covers the day, so
      # `seasonal_challenge.id` raises NoMethodError. The DAD participation has
      # already been created and current_rollover is NOT advanced.
      expect { rollover! }.to raise_error(NoMethodError)
      expect(Participation.where(user_id: user.id, challenge_id: 1).count).to eq(1)
      expect(current_rollover).to eq(d(12, 21))
    end

    it 'survives a day outside every season when nobody submitted' do
      set_rollover(d(12, 21))
      travel_to(Time.utc(2022, 12, 22, 0, 5))
      rollover!
      expect(current_rollover).to eq(d(12, 22))
    end
  end

  describe 'step 2: DAD streaks (dad_frequency 1)' do
    it 'starts a streak, awards DAD level 1 and sets highest_level' do
      user = artist
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))

      user.reload
      expect(user.current_streak).to eq(1)
      expect(user.longest_streak).to eq(1)
      expect(user.highest_level).to eq(1)
      expect(user.dad_frequency).to eq(1)
      expect(user.new_frequency).to be_nil
      expect(user.approved).to eq(false)
      award = Award.find_by!(user_id: user.id)
      expect(award.badge.name).to eq('DAD Streak Badge')
      expect(award).to have_attributes(prestige: 1, date_received: d(7, 16))
      expect(Award.where(user_id: user.id).count).to eq(1)
    end

    it 'builds a streak over consecutive days' do
      user = artist
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      submit!(user, Time.utc(2022, 7, 16, 10))
      process_day!(d(7, 16))
      submit!(user, Time.utc(2022, 7, 17, 22))
      process_day!(d(7, 17))

      expect(dad_part(user)).to have_attributes(score: 3, active: true, last_submission_date: d(7, 18),
                                                next_submission_date: d(7, 19), processed: d(7, 17),
                                                submitted: false)
      expect(season_part(user)).to have_attributes(score: 3, last_submission_date: d(7, 18),
                                                   next_submission_date: d(7, 19))
      expect(user.reload).to have_attributes(current_streak: 3, longest_streak: 3, highest_level: 1)
      expect(Award.where(user_id: user.id).pluck(:prestige, :date_received)).to eq([[1, d(7, 16)]])
      expect(current_rollover).to eq(d(7, 18))
    end

    it 'counts only one submission per day' do
      user = artist
      3.times { |i| submit!(user, Time.utc(2022, 7, 15, 8 + i)) }
      process_day!(d(7, 15))
      expect(dad_part(user).score).to eq(1)
      expect(season_part(user).score).to eq(1)
      expect(user.reload.current_streak).to eq(1)
    end

    it 'eliminates the participation when a day is missed' do
      user = artist(new_frequency: nil)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      user.update_column(:new_frequency, 3) # e.g. set by a later submission form
      process_day!(d(7, 16))

      expect(dad_part(user)).to have_attributes(active: false, eliminated: true, score: 1,
                                                end_date: d(7, 16), processed: d(7, 16))
      user.reload
      expect(user.current_streak).to eq(0)
      expect(user.longest_streak).to eq(1)
      expect(user.new_frequency).to be_nil
      expect(user.highest_level).to eq(1)
      expect(Award.where(user_id: user.id).count).to eq(1)
      # The seasonal challenge is not streak based: it is never eliminated.
      expect(season_part(user)).to have_attributes(active: true, eliminated: false, score: 1,
                                                   last_submission_date: d(7, 17),
                                                   next_submission_date: d(7, 18))
    end

    it 'rejoins with a fresh participation after elimination, keeping longest_streak' do
      user = artist(longest_streak: 10)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      process_day!(d(7, 16)) # missed -> eliminated
      submit!(user, Time.utc(2022, 7, 17, 10))
      process_day!(d(7, 17))

      parts = Participation.where(user_id: user.id, challenge_id: 1).order(:id)
      expect(parts.map { |p| [p.active, p.eliminated, p.score] }).to eq([[false, true, 1], [true, false, 1]])
      expect(parts.last).to have_attributes(start_date: d(7, 17), last_submission_date: d(7, 18),
                                            next_submission_date: d(7, 19))
      expect(user.reload).to have_attributes(current_streak: 1, longest_streak: 10)
      # Season participation stayed active, so no second one is created.
      expect(Participation.where(user_id: user.id, challenge_id: current_season.id).count).to eq(1)
      expect(season_part(user).score).to eq(2)
    end

    it 'upgrades the existing DAD award at score 5 (level 2)' do
      user = artist(highest_level: 1, current_streak: 4, longest_streak: 4)
      award = Award.create!(user_id: user.id, badge_id: 1, prestige: 1, date_received: d(7, 12))
      participation!(user, 1, score: 4, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                              start: d(7, 11))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))

      expect(award.reload).to have_attributes(prestige: 2, date_received: d(7, 16))
      expect(Award.where(user_id: user.id).count).to eq(1)
      expect(user.reload).to have_attributes(highest_level: 2, current_streak: 5, longest_streak: 5)
    end

    it 'never downgrades an existing higher DAD award or highest_level' do
      user = artist(highest_level: 5, longest_streak: 40, approved: true)
      award = Award.create!(user_id: user.id, badge_id: 1, prestige: 5, date_received: d(1, 1))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(award.reload).to have_attributes(prestige: 5, date_received: d(1, 1))
      expect(user.reload).to have_attributes(highest_level: 5, current_streak: 1, longest_streak: 40)
    end

    it 'overwrites highest_level downwards when the user has no DAD award row' do
      # Characterization: highest_level is assigned (not maxed) when a new award is created.
      user = artist(highest_level: 5)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(user.reload.highest_level).to eq(1)
    end

    context 'when reaching level 3 (score 11)' do
      def level_three_setup
        user = artist(highest_level: 2, current_streak: 10, longest_streak: 10)
        Award.create!(user_id: user.id, badge_id: 1, prestige: 2, date_received: d(7, 10))
        participation!(user, 1, score: 10, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                                start: d(7, 5))
        submit!(user, Time.utc(2022, 7, 15, 10))
        user
      end

      it 'auto-approves the user, logging the first admin as the approver' do
        admin = admin_user(name: 'the-admin')
        user = level_three_setup
        process_day!(d(7, 15))

        user.reload
        expect(user.highest_level).to eq(3)
        expect(user.approved).to eq(true)
        log = ModeratorLog.find_by!(target_type: 'User', target_id: user.id)
        expect(log.user_id).to eq(admin.id)
        expect(log.action).to eq("the-admin has approved #{user.name}.")
        expect(log.reason).to eq("User #{user.name} (id=#{user.id}) was automatically approved for reaching level 3.")
        expect(current_rollover).to eq(d(7, 16))
      end

      it 'crashes when there is no admin, leaving the day half processed' do
        user = level_three_setup
        # PINNED BUG: User.where(is_admin: true).first is nil, so User#approve calls
        # nil.username -> NoMethodError. Steps 1-6 are already committed but
        # current_rollover is not advanced.
        expect { process_day!(d(7, 15)) }.to raise_error(NoMethodError)
        user.reload
        expect(user.highest_level).to eq(3)
        expect(user.approved).to eq(false)
        expect(dad_part(user)).to have_attributes(score: 11, processed: d(7, 15))
        expect(current_rollover).to eq(d(7, 15))

        # Re-running once an admin exists approves without re-scoring the participation.
        admin_user
        rollover!
        expect(user.reload.approved).to eq(true)
        expect(dad_part(user).score).to eq(11)
        expect(current_rollover).to eq(d(7, 16))
      end

      it 'does not crash without an admin when the user is already approved' do
        user = level_three_setup
        user.update_column(:approved, true)
        process_day!(d(7, 15))
        expect(user.reload.highest_level).to eq(3)
        expect(current_rollover).to eq(d(7, 16))
      end
    end

    it 'auto-approves any unapproved user with highest_level >= 3, even inactive ones' do
      admin_user
      idle = create(:user, highest_level: 4, approved: false)
      low = create(:user, highest_level: 2, approved: false)
      process_day!(d(7, 15))
      expect(idle.reload.approved).to eq(true)
      expect(low.reload.approved).to eq(false)
    end
  end

  describe 'step 2: DAD frequency windows' do
    it 'dad_frequency 2: window of two days, first submission counts, late sub keeps streak' do
      user = artist(dad_frequency: 2)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(dad_part(user)).to have_attributes(score: 1, last_submission_date: d(7, 16),
                                                next_submission_date: d(7, 18), submitted: false)

      process_day!(d(7, 16)) # nothing submitted, window not over yet
      expect(dad_part(user)).to have_attributes(active: true, score: 1, last_submission_date: d(7, 16),
                                                next_submission_date: d(7, 18), processed: d(7, 16))

      submit!(user, Time.utc(2022, 7, 17, 10))
      process_day!(d(7, 17))
      expect(dad_part(user)).to have_attributes(active: true, score: 2, last_submission_date: d(7, 18),
                                                next_submission_date: d(7, 20), submitted: false)
      expect(user.reload.current_streak).to eq(2)
    end

    it 'dad_frequency 2: two submissions in one window count once' do
      user = artist(dad_frequency: 2)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      submit!(user, Time.utc(2022, 7, 16, 10))
      process_day!(d(7, 16))
      expect(dad_part(user)).to have_attributes(score: 2, submitted: true,
                                                last_submission_date: d(7, 16), next_submission_date: d(7, 18))
      submit!(user, Time.utc(2022, 7, 17, 10))
      process_day!(d(7, 17))
      expect(dad_part(user)).to have_attributes(score: 2, submitted: false,
                                                last_submission_date: d(7, 18), next_submission_date: d(7, 20))
      expect(user.reload.current_streak).to eq(2)
    end

    it 'dad_frequency 2: missing the whole window eliminates at its end' do
      user = artist(dad_frequency: 2)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      process_day!(d(7, 16))
      expect(dad_part(user).active).to eq(true)
      process_day!(d(7, 17))
      expect(dad_part(user)).to have_attributes(active: false, eliminated: true, end_date: d(7, 17))
      expect(user.reload.current_streak).to eq(0)
    end

    it 'dad_frequency 7: weekly window' do
      user = artist(dad_frequency: 7)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(dad_part(user)).to have_attributes(last_submission_date: d(7, 16), next_submission_date: d(7, 23))
      (16..21).each { |day| process_day!(d(7, day)) }
      expect(dad_part(user)).to have_attributes(active: true, score: 1)
      submit!(user, Time.utc(2022, 7, 22, 23, 30))
      process_day!(d(7, 22))
      expect(dad_part(user)).to have_attributes(active: true, score: 2, last_submission_date: d(7, 23),
                                                next_submission_date: d(7, 30))
      # The season (daily, not streak based) is never eliminated but only scores on submission days.
      expect(season_part(user)).to have_attributes(active: true, score: 2)
    end

    it 'applies new_frequency on the first day: next date computed from the old last date' do
      user = artist(dad_frequency: 1, new_frequency: 2)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      user.reload
      expect(user.dad_frequency).to eq(2)
      expect(user.new_frequency).to be_nil
      # last 07-15 + 2 = 07-17; today (07-16) != 07-17 so the window is not rolled.
      expect(dad_part(user)).to have_attributes(score: 1, submitted: true,
                                                last_submission_date: d(7, 15), next_submission_date: d(7, 17))
    end

    it 'applies new_frequency, clamping next_submission_date to today and rolling the window' do
      user = artist(dad_frequency: 7, new_frequency: 1)
      participation!(user, 1, score: 6, last: d(7, 9), next_date: d(7, 16), processed: d(7, 14))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(user.reload.dad_frequency).to eq(1)
      expect(dad_part(user)).to have_attributes(score: 7, submitted: false,
                                                last_submission_date: d(7, 16), next_submission_date: d(7, 17))
    end

    it 'new_frequency 0 (submission form without postfrequency) freezes the participation forever' do
      user = artist(dad_frequency: 1, new_frequency: 0)
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))
      expect(user.reload.dad_frequency).to eq(0)
      expect(dad_part(user)).to have_attributes(last_submission_date: d(7, 16), next_submission_date: d(7, 16))
      # Characterization: with an empty window the user is never eliminated and never scores.
      (16..20).each { |day| process_day!(d(7, day)) }
      submit!(user, Time.utc(2022, 7, 21, 10))
      process_day!(d(7, 21))
      expect(dad_part(user)).to have_attributes(active: true, eliminated: false, score: 1,
                                                last_submission_date: d(7, 16),
                                                next_submission_date: d(7, 16), processed: d(7, 21))
    end

    it 'crashes for a user with neither dad_frequency nor new_frequency' do
      user = create(:user, dad_frequency: nil, new_frequency: nil)
      submit!(user, Time.utc(2022, 7, 15, 10))
      travel_to(Time.utc(2022, 7, 16, 0, 5))
      # PINNED BUG: `p_user.dad_frequency.days` with nil dad_frequency -> NoMethodError.
      expect { rollover! }.to raise_error(NoMethodError)
      expect(current_rollover).to eq(d(7, 15))
    end

    it 'end-to-end: the submission form sets new_frequency which the rollover applies' do
      user = create(:user, dad_frequency: nil)
      log_in_as(user)
      post '/submissions', params: { submission: { drawing: png_upload, nsfw_level: 1, title: 'x' },
                                     postfrequency: '2' }
      expect(response).to have_http_status(:redirect)
      expect(user.reload.new_frequency).to eq(2)
      expect(ChallengeEntry.where(user_id: user.id).pluck(:challenge_id)).to contain_exactly(1, current_season.id)

      process_day!(d(7, 15))
      expect(user.reload).to have_attributes(dad_frequency: 2, new_frequency: nil, current_streak: 1)
      expect(dad_part(user)).to have_attributes(score: 1, last_submission_date: d(7, 15),
                                                next_submission_date: d(7, 17))
    end
  end

  describe 'step 3: seasonal participations' do
    it 'awards the season badge without touching highest_level' do
      user = artist(highest_level: 2)
      participation!(user, current_season.id, score: 12, last: d(7, 15), next_date: d(7, 16),
                                              processed: d(7, 14), start: d(6, 21))
      participation!(user, 1, score: 12, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14))
      Award.create!(user_id: user.id, badge_id: 1, prestige: 3, date_received: d(7, 1))
      submit!(user, Time.utc(2022, 7, 15, 10))
      process_day!(d(7, 15))

      season_award = Award.joins(:badge).find_by!(user_id: user.id, badges: { name: 'Summer 2022 Participation Badge' })
      expect(season_award).to have_attributes(prestige: 1, date_received: d(7, 16))
      expect(season_part(user).score).to eq(13)
      # DAD score 13 maps to prestige 3, equal to the existing award, so highest_level
      # (only written on award create/upgrade) stays at its stale value.
      expect(user.reload.highest_level).to eq(2)
    end

    it 'ends the season participation on the season end date and starts the next season' do
      set_rollover(d(9, 21))
      user = artist
      participation!(user, 1, score: 5, last: d(9, 21), next_date: d(9, 22), processed: d(9, 20))
      participation!(user, current_season.id, score: 50, last: d(9, 21), next_date: d(9, 22),
                                              processed: d(9, 20), start: d(6, 21))
      submit!(user, Time.utc(2022, 9, 21, 10))
      process_day!(d(9, 21))

      expect(season_part(user)).to have_attributes(active: false, eliminated: false, score: 51,
                                                   end_date: d(9, 22))
      # STEP 5 excludes seasonal challenges: no "has ended" notifications.
      expect(Notification.count).to eq(0)

      autumn = Challenge.find_by!(name: 'Autumn Challenge 2022')
      submit!(user, Time.utc(2022, 9, 22, 10), [1, autumn.id])
      process_day!(d(9, 22))
      expect(season_part(user, autumn)).to have_attributes(active: true, score: 1, start_date: d(9, 22))
      expect(dad_part(user).score).to eq(7)
    end
  end

  describe 'step 3: user-created challenges' do
    it 'eliminates streak-based participants who miss a window (user streak untouched)' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 30), streak_based: true)
      user = artist(current_streak: 4)
      participation!(user, challenge.id, score: 3, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                                         start: d(7, 10))
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: false, eliminated: true, end_date: d(7, 15), score: 3,
                                      processed: d(7, 15))
      expect(user.reload.current_streak).to eq(4)
    end

    it 'scores streak-based participants once per window and awards the badge without highest_level' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 30), postfrequency: 1, streak_based: true,
                                    maps: [[2, 1], [4, 2]])
      user = artist(highest_level: 0)
      participation!(user, challenge.id, score: 1, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                                         start: d(7, 10))
      2.times { |i| submit!(user, Time.utc(2022, 7, 15, 10 + i), [challenge.id]) }
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: true, score: 2, submitted: false,
                                      last_submission_date: d(7, 16), next_submission_date: d(7, 17))
      award = Award.find_by!(user_id: user.id)
      expect(award.badge.challenge_id).to eq(challenge.id)
      expect(award).to have_attributes(prestige: 1, date_received: d(7, 16))
      expect(user.reload.highest_level).to eq(0)
    end

    it 'never eliminates participants of non-streak challenges; the window still advances' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 30), postfrequency: 3, streak_based: false)
      user = artist
      participation!(user, challenge.id, score: 0, last: d(7, 13), next_date: d(7, 16), processed: d(7, 14),
                                         start: d(7, 10))
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: true, eliminated: false, score: 0, submitted: false,
                                      last_submission_date: d(7, 16), next_submission_date: d(7, 19))
    end

    it 'postfrequency 0: score is the count of all entries since the start, window never moves' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 30), postfrequency: 0, maps: [[2, 1], [4, 2]])
      user = artist
      participation!(user, challenge.id, score: 0, last: d(7, 10), next_date: d(7, 30), processed: d(7, 14),
                                         start: d(7, 10))
      submit!(user, Time.utc(2022, 7, 12, 10), [challenge.id])
      submit!(user, Time.utc(2022, 7, 15, 10), [challenge.id])
      submit!(user, Time.utc(2022, 7, 15, 11), [challenge.id])
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(score: 3, last_submission_date: d(7, 10), next_submission_date: d(7, 30),
                                      submitted: false)
      expect(Award.find_by!(user_id: user.id).prestige).to eq(1)

      submit!(user, Time.utc(2022, 7, 16, 10), [challenge.id])
      process_day!(d(7, 16))
      expect(part.reload.score).to eq(4)
      expect(Award.where(user_id: user.id).pluck(:prestige, :date_received)).to eq([[2, d(7, 17)]])
    end

    it 'deactivates participations when the challenge end date is reached and notifies recent submitters' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 16), postfrequency: 1)
      user = artist
      participation!(user, challenge.id, score: 4, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                                         start: d(7, 10))
      submit!(user, Time.utc(2022, 7, 15, 10), [challenge.id])
      recent = create(:user)
      create(:submission, user: recent, created_at: Time.utc(2022, 7, 2, 0, 0, 0))
      stale = create(:user)
      create(:submission, user: stale, created_at: Time.utc(2022, 7, 1, 23, 59, 59))
      create(:user) # never submitted
      process_day!(d(7, 15))

      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: false, eliminated: false, score: 5, end_date: d(7, 16))
      notes = Notification.where(source_type: 'Challenge', source_id: challenge.id)
      expect(notes.pluck(:user_id)).to contain_exactly(user.id, recent.id)
      expect(notes.first).to have_attributes(body: "#{challenge.name} has ended. Why not check out some of the entries?",
                                             url: "/challenges/#{challenge.id}/entries")
    end

    it 'eliminates rather than completes a streak-based participant who misses the last window' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 16), streak_based: true)
      user = artist
      participation!(user, challenge.id, score: 4, last: d(7, 15), next_date: d(7, 16), processed: d(7, 14),
                                         start: d(7, 10))
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: false, eliminated: true, end_date: d(7, 15))
    end

    it 'skips participations that were not processed the day before (processed mismatch)' do
      challenge = custom_challenge!(start: d(7, 10), finish: d(7, 30), streak_based: true)
      user = artist
      participation!(user, challenge.id, score: 3, last: d(7, 15), next_date: d(7, 16), processed: d(7, 12),
                                         start: d(7, 10))
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: true, score: 3, processed: d(7, 12))
    end
  end

  describe 'step 4: starting participations' do
    it 'activates joined participations on the start date and notifies them (streak-based text)' do
      challenge = custom_challenge!(start: d(7, 16), finish: d(7, 30), postfrequency: 2, streak_based: true)
      user = artist
      log_in_as(user)
      get "/challenges/#{challenge.id}", params: { join: 1 }
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: nil, score: 0, start_date: d(7, 16), processed: nil)

      process_day!(d(7, 15))
      expect(part.reload).to have_attributes(active: true, score: 0, eliminated: false, processed: d(7, 15),
                                             last_submission_date: d(7, 16), next_submission_date: d(7, 18))
      note = Notification.find_by!(user_id: user.id, source_id: challenge.id)
      expect(note).to have_attributes(
        source_type: 'Challenge', url: "/challenges/#{challenge.id}",
        body: "#{challenge.name} has started. Beware, this is an elimination-based challenge! Don't forget to submit."
      )

      # It is processed by step 3 from the next night on.
      submit!(user, Time.utc(2022, 7, 16, 10), [challenge.id])
      process_day!(d(7, 16))
      expect(part.reload).to have_attributes(score: 1, submitted: true, processed: d(7, 16))
      process_day!(d(7, 17))
      expect(part.reload).to have_attributes(active: true, score: 1, submitted: false,
                                             last_submission_date: d(7, 18), next_submission_date: d(7, 20))
    end

    it 'uses the end date as the window for postfrequency 0 and the plain start text' do
      challenge = custom_challenge!(start: d(7, 16), finish: d(7, 30), postfrequency: 0)
      user = artist
      Participation.create!(user_id: user.id, challenge_id: challenge.id, score: 0, start_date: d(7, 16))
      other = Participation.create!(user_id: artist.id, challenge_id: challenge.id, score: 0,
                                    start_date: d(7, 17))
      process_day!(d(7, 15))
      part = Participation.find_by!(user_id: user.id, challenge_id: challenge.id)
      expect(part).to have_attributes(active: true, last_submission_date: d(7, 16),
                                      next_submission_date: d(7, 30))
      expect(Notification.find_by!(user_id: user.id).body)
        .to eq("#{challenge.name} has started. It's time to start working on your submissions!")
      expect(other.reload.active).to be_nil
      expect(Notification.where(user_id: other.user_id)).to be_empty
    end
  end

  describe 'step 6: monthly houses' do
    it 'creates three houses when the script runs on the 1st of the month' do
      set_rollover(d(7, 31))
      process_day!(d(7, 31))
      expect(House.order(:house_name).pluck(:house_name, :house_start))
        .to eq([['House 1', d(8, 1)], ['House 2', d(8, 1)], ['House 3', d(8, 1)]])
    end

    it 'creates no houses on other days' do
      process_day!(d(7, 15))
      expect(House.count).to eq(0)
    end

    it 'uses the wall clock: each catch-up run on the 1st creates another three houses' do
      set_rollover(d(7, 29))
      travel_to(Time.utc(2022, 8, 1, 0, 5))
      3.times { rollover! }
      expect(current_rollover).to eq(d(8, 1))
      # PINNED BUG: House#house_name_unique compares `id != NULL` for new records, which never
      # matches, so duplicate "House 1..3" rows are created on every run that happens on the 1st.
      expect(House.count).to eq(9)
      expect(House.group(:house_name).count).to eq('House 1' => 3, 'House 2' => 3, 'House 3' => 3)
    end

    it 'uses the wall clock: a late rollover for the 31st on the 2nd creates no houses' do
      set_rollover(d(7, 31))
      travel_to(Time.utc(2022, 8, 2, 0, 5))
      rollover!
      expect(current_rollover).to eq(d(8, 1))
      expect(House.count).to eq(0)
    end
  end

  describe 'step 9: account deletions' do
    it 'destroys users marked for deletion whose deletion_date is the wall-clock date' do
      doomed = create(:user, marked_for_deletion: true, deletion_date: d(7, 16))
      sub = submit!(doomed, Time.utc(2022, 7, 10, 10), [1])
      later = create(:user, marked_for_deletion: true, deletion_date: d(7, 17))
      unmarked = create(:user, marked_for_deletion: false, deletion_date: d(7, 16))
      condemned = create(:user, marked_for_deletion: true, deletion_date: d(7, 16), marked_for_death: true)
      process_day!(d(7, 15))

      expect(User.exists?(doomed.id)).to eq(false)
      expect(Submission.exists?(sub.id)).to eq(false)
      expect(ChallengeEntry.where(user_id: doomed.id)).to be_empty
      expect(User.exists?(later.id)).to eq(true)
      expect(User.exists?(unmarked.id)).to eq(true)
      # before_destroy aborts for marked_for_death users; the rollover silently continues.
      expect(User.exists?(condemned.id)).to eq(true)
      expect(current_rollover).to eq(d(7, 16))
    end

    it 'misses deletions whose date passed while the rollover was behind' do
      user = create(:user, marked_for_deletion: true, deletion_date: d(7, 16))
      travel_to(Time.utc(2022, 7, 17, 0, 5))
      rollover! # processes 07-15 on 07-17
      rollover! # processes 07-16 on 07-17
      expect(User.exists?(user.id)).to eq(true)
    end
  end

  describe 'catching up after missed nights' do
    it 'processes one day per run and needs one run per missed day' do
      set_rollover(d(7, 13))
      user = artist
      submit!(user, Time.utc(2022, 7, 13, 10))
      submit!(user, Time.utc(2022, 7, 14, 10))
      submit!(user, Time.utc(2022, 7, 15, 10))
      travel_to(Time.utc(2022, 7, 16, 0, 5))

      rollover!
      expect(current_rollover).to eq(d(7, 14))
      expect(dad_part(user)).to have_attributes(score: 1, last_submission_date: d(7, 14),
                                                next_submission_date: d(7, 15))
      rollover!
      rollover!
      expect(current_rollover).to eq(d(7, 16))
      expect(dad_part(user)).to have_attributes(score: 3, active: true, last_submission_date: d(7, 16),
                                                next_submission_date: d(7, 17))
      expect(season_part(user).score).to eq(3)
      expect(user.reload.current_streak).to eq(3)
      # PINNED BUG: once caught up, the `return` guard raises LocalJumpError.
      expect { rollover! }.to raise_error(LocalJumpError)
    end

    it 'catch-up runs eliminate users who missed a day in the backlog' do
      set_rollover(d(7, 13))
      user = artist
      submit!(user, Time.utc(2022, 7, 13, 10))
      submit!(user, Time.utc(2022, 7, 15, 10))
      travel_to(Time.utc(2022, 7, 16, 0, 5))
      3.times { rollover! }
      parts = Participation.where(user_id: user.id, challenge_id: 1).order(:id)
      expect(parts.map { |p| [p.active, p.eliminated, p.score, p.end_date] })
        .to eq([[false, true, 1, d(7, 14)], [true, false, 1, nil]])
    end

    it 'skipped participations (processed lagging two days) are never processed again' do
      user = artist
      participation!(user, 1, score: 7, last: d(7, 14), next_date: d(7, 15), processed: d(7, 13))
      process_day!(d(7, 15))
      process_day!(d(7, 16))
      expect(dad_part(user)).to have_attributes(active: true, score: 7, processed: d(7, 13))
    end
  end
end
