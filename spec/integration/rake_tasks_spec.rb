# frozen_string_literal: true

# Characterization specs for the non-rollover tasks in lib/tasks/dad_tasks.rake.
# Time is frozen at 2022-07-15 12:00 UTC; seed_site! has already run
# update_database and update_patch_notes and created SiteStatus(2022-07-15).
RSpec.describe 'dad_tasks rake tasks' do
  def d(month, day, year = 2022)
    Date.new(year, month, day)
  end

  # Runs a task capturing its stdout; optionally feeds $stdin.
  def run_captured(name, *args, stdin: nil)
    out = StringIO.new
    original_out = $stdout
    original_in = $stdin
    $stdout = out
    $stdin = StringIO.new(stdin) if stdin
    run_task(name, *args)
    out.string
  ensure
    $stdout = original_out
    $stdin = original_in
  end

  def entry!(user, challenge, at)
    submission = create(:submission, user: user, created_at: at, updated_at: at)
    ChallengeEntry.create!(challenge_id: challenge.id, submission_id: submission.id, user_id: user.id,
                           created_at: at, updated_at: at)
  end

  describe 'init_site_status' do
    it 'creates another SiteStatus row for today; .first stays the original' do
      # NOTE: the harness's seed_site! runs outside the DatabaseCleaner transaction, so
      # SiteStatus rows accumulate across examples; only assert the delta here.
      SiteStatus.first.update!(current_rollover: d(7, 1))
      expect { run_captured('dad_tasks:init_site_status') }.to change(SiteStatus, :count).by(1)
      expect(SiteStatus.order(:id).last.current_rollover).to eq(d(7, 15))
      expect(SiteStatus.first.current_rollover).to eq(d(7, 1))
    end
  end

  describe 'update_database' do
    it 'loads 20 challenges, 20 badges and 120 badge maps with DAD as id 1' do
      expect(Challenge.count).to eq(20)
      expect(Badge.count).to eq(20)
      expect(BadgeMap.count).to eq(120)
      expect(dad_challenge).to have_attributes(name: 'Do Art Daily', start_date: d(4, 2, 2018), end_date: nil,
                                               streak_based: true, rejoinable: true, seasonal: false,
                                               postfrequency: -1, is_site_challenge: true, creator_id: nil,
                                               nsfw_level: 1, soft_deleted: false)
      expect(current_season).to have_attributes(start_date: d(6, 21), end_date: d(9, 22), streak_based: false,
                                                seasonal: true, postfrequency: 1, is_site_challenge: true)
      dad_maps = BadgeMap.where(challenge_id: 1).order(:prestige)
      expect(dad_maps.count).to eq(25)
      expect(dad_maps.first(5).map { |m| [m.prestige, m.required_score] })
        .to eq([[1, 1], [2, 5], [3, 11], [4, 19], [5, 29]])
      expect(dad_maps.last).to have_attributes(prestige: 25, required_score: 649)
      dad_badge = Badge.find_by!(name: 'DAD Streak Badge')
      expect(dad_badge).to have_attributes(challenge_id: 1, nsfw_level: 1,
                                           direct_image: 'https://s3.us-east-2.amazonaws.com/do-art-daily-public/New+DAD+Badge.png')
      expect(dad_maps.pluck(:badge_id).uniq).to eq([dad_badge.id])
      expect(BadgeMap.where(challenge_id: current_season.id).order(:prestige).pluck(:required_score))
        .to eq([13, 39, 66, 79, 93])
      expect(BadgeMap.where(challenge_id: Challenge.find_by!(name: 'Autumn Challenge 2022').id).count).to eq(5)
    end

    it 'is idempotent and restores edited site data without touching user challenges' do
      ids = Challenge.order(:id).pluck(:id, :name)
      current_season.update!(description: 'edited', end_date: d(12, 31))
      BadgeMap.find_by!(challenge_id: 1, prestige: 1).update!(required_score: 99, description: 'edited')
      creator = create(:user)
      custom = Challenge.create!(name: 'Mine', description: 'x', start_date: d(8, 1), end_date: d(8, 9),
                                 postfrequency: 1, nsfw_level: 1, creator_id: creator.id)

      run_captured('dad_tasks:update_database')
      expect(Challenge.count).to eq(21)
      expect(Badge.count).to eq(20)
      expect(BadgeMap.count).to eq(120)
      expect(Challenge.where.not(id: custom.id).order(:id).pluck(:id, :name)).to eq(ids)
      expect(current_season.end_date).to eq(d(9, 22))
      expect(current_season.description).to start_with('Can you draw every day of the summer?')
      expect(BadgeMap.find_by!(challenge_id: 1, prestige: 1))
        .to have_attributes(required_score: 1, description: 'Level 1 - 1 submission submitted.')
      expect(custom.reload).to have_attributes(is_site_challenge: false, creator_id: creator.id)
    end
  end

  describe 'update_patch_notes' do
    it 'creates 13 patch notes and attaches 72 entries when ids line up, and is idempotent' do
      PatchEntry.delete_all
      PatchNote.delete_all
      ActiveRecord::Base.connection.reset_pk_sequence!('patch_notes')
      run_captured('dad_tasks:update_patch_notes')
      expect(PatchNote.count).to eq(13)
      expect(PatchEntry.count).to eq(72)
      first = PatchNote.order(:id).first
      expect(first).to have_attributes(id: 1, patch: '0.9', title: nil)
      expect(PatchNote.find_by!(patch: '0.9.1').title).to eq('Linktopia')
      expect(PatchEntry.where(patchnote_id: 5).count).to eq(18)

      run_captured('dad_tasks:update_patch_notes')
      expect(PatchNote.count).to eq(13)
      expect(PatchEntry.count).to eq(72)
    end

    it 'attaches no entries when the patch_notes id sequence does not start at 1' do
      PatchEntry.delete_all
      PatchNote.delete_all
      ActiveRecord::Base.connection.execute("SELECT setval('patch_notes_id_seq', 100)")
      run_captured('dad_tasks:update_patch_notes')
      expect(PatchNote.count).to eq(13)
      # PINNED BUG (data loader): entries are matched to notes by auto-increment id, so any
      # offset in the sequence silently drops every patch entry.
      expect(PatchEntry.count).to eq(0)
    end

    it 're-creates a deleted note without its entries' do
      PatchEntry.delete_all
      PatchNote.delete_all
      ActiveRecord::Base.connection.reset_pk_sequence!('patch_notes')
      run_captured('dad_tasks:update_patch_notes')
      note = PatchNote.find_by!(patch: '0.9')
      PatchEntry.where(patchnote_id: note.id).delete_all
      note.destroy
      run_captured('dad_tasks:update_patch_notes')
      expect(PatchNote.count).to eq(13)
      expect(PatchNote.find_by!(patch: '0.9').id).to eq(14)
      expect(PatchEntry.count).to eq(67)
    end
  end

  describe 'fix_seasonal' do
    let(:user) { create(:user) }

    it 'recounts distinct submission days from the season start up to (excluding) today' do
      part = Participation.create!(user: user, challenge: current_season, active: true, score: 40,
                                   start_date: d(6, 21))
      entry!(user, current_season, Time.utc(2022, 6, 21, 0, 0, 0))
      entry!(user, current_season, Time.utc(2022, 6, 21, 23, 0, 0))
      entry!(user, current_season, Time.utc(2022, 6, 25, 12))
      entry!(user, current_season, Time.utc(2022, 7, 14, 23, 59, 59))
      entry!(user, current_season, Time.utc(2022, 7, 15, 1)) # today: not counted
      entry!(user, dad_challenge, Time.utc(2022, 7, 1, 1))   # other challenge: not counted
      entry!(user, Challenge.find_by!(name: 'Spring Challenge 2022'), Time.utc(2022, 7, 2, 1))

      out = run_captured('dad_tasks:fix_seasonal', user.id.to_s, current_season.id.to_s)
      expect(out).to eq("Old score: 40. New score: 3\n")
      expect(part.reload.score).to eq(3)
      expect(Award.count).to eq(0)
    end

    it 'tries to create a missing award but it fails validation' do
      part = Participation.create!(user: user, challenge: current_season, active: true, score: 0,
                                   start_date: d(6, 21))
      13.times { |i| entry!(user, current_season, Time.utc(2022, 6, 21, 10) + i.days) }
      out = run_captured('dad_tasks:fix_seasonal', user.id.to_s, current_season.id.to_s)
      expect(out).to eq("Old score: 0. New score: 13\nAward not found. Creating one.\n")
      expect(part.reload.score).to eq(13)
      # PINNED BUG: Award.create omits date_received (presence validated), so no award is saved.
      expect(Award.count).to eq(0)
    end

    it 'overwrites an existing award prestige, even downwards' do
      Participation.create!(user: user, challenge: current_season, active: true, score: 70, start_date: d(6, 21))
      badge = Badge.find_by!(name: 'Summer 2022 Participation Badge')
      award = Award.create!(user: user, badge: badge, prestige: 3, date_received: d(7, 1))
      13.times { |i| entry!(user, current_season, Time.utc(2022, 6, 21, 10) + i.days) }
      out = run_captured('dad_tasks:fix_seasonal', user.id.to_s, current_season.id.to_s)
      expect(out).to eq("Old score: 70. New score: 13\nChanging prestige from 3 to 1.\n")
      expect(award.reload).to have_attributes(prestige: 1, date_received: d(7, 1))
    end

    it 'uses the end date for a finished season' do
      spring = Challenge.find_by!(name: 'Spring Challenge 2022')
      part = Participation.create!(user: user, challenge: spring, active: false, score: 0, start_date: d(3, 20))
      entry!(user, spring, Time.utc(2022, 6, 20, 10))
      entry!(user, spring, Time.utc(2022, 6, 21, 10)) # end date is exclusive
      run_captured('dad_tasks:fix_seasonal', user.id.to_s, spring.id.to_s)
      expect(part.reload.score).to eq(1)
    end

    it 'does nothing for non-seasonal challenges or missing participations' do
      part = Participation.create!(user: user, challenge: dad_challenge, active: true, score: 9, start_date: d(7, 1))
      expect(run_captured('dad_tasks:fix_seasonal', user.id.to_s, '1')).to eq('')
      expect(part.reload.score).to eq(9)
      expect(run_captured('dad_tasks:fix_seasonal', user.id.to_s, current_season.id.to_s)).to eq('')
    end

    it 'raises for an unknown user or challenge' do
      # PINNED BUG: User.find / Challenge.find raise before the `next if blank?` guards.
      expect { run_captured('dad_tasks:fix_seasonal', '999999', current_season.id.to_s) }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect { run_captured('dad_tasks:fix_seasonal', user.id.to_s, '999999') }
        .to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  describe 'purge_unverified_users' do
    it 'destroys accounts unverified for more than a day' do
      old = create(:user, verified: false, email_verification_sent_at: Time.utc(2022, 7, 14, 12, 0, 0))
      session_row = UserSession.create!(user_id: old.id, ip_address: '1.2.3.4')
      fresh = create(:user, verified: false, email_verification_sent_at: Time.utc(2022, 7, 14, 12, 0, 1))
      never_sent = create(:user, verified: false, email_verification_sent_at: nil)
      verified = create(:user, verified: true, email_verification_sent_at: Time.utc(2022, 1, 1))

      out = run_captured('dad_tasks:purge_unverified_users')
      expect(out).to eq("Deleting 1 unverified accounts.\n")
      expect(User.exists?(old.id)).to eq(false)
      expect(session_row.reload.user_id).to be_nil
      expect(User.where(id: [fresh.id, never_sent.id, verified.id]).count).to eq(3)
    end

    it 'reports when there is nothing to purge' do
      create(:user, verified: true)
      expect(run_captured('dad_tasks:purge_unverified_users')).to eq("There are no unverified accounts to be deleted.\n")
    end
  end

  describe 'kill_user' do
    let(:victim) { create(:user, name: 'victim', display_name: 'Vic') }

    def populate(user)
      sub = create(:submission, user: user)
      ChallengeEntry.create!(challenge_id: 1, submission_id: sub.id, user_id: user.id)
      Award.create!(user: user, badge_id: 1, prestige: 1, date_received: d(7, 1))
      Participation.create!(user: user, challenge_id: 1, active: true, score: 1, start_date: d(7, 1))
      Notification.create!(user: user, body: 'hi', source_type: 'Challenge', source_id: 1)
      Comment.create!(user: user, body: 'yo', source_type: 'Submission', source_id: sub.id)
      SiteBan.create!(user: user, expiration: d(8, 1), reason: 'bad')
      UserSession.create!(user_id: user.id, ip_address: '1.1.1.1')
      Challenge.create!(name: 'Victim Challenge', description: 'x', start_date: d(8, 1), end_date: d(8, 9),
                        postfrequency: 1, nsfw_level: 1, creator_id: user.id)
    end

    it 'obliterates the user after confirmation' do
      challenge = populate(victim)
      out = run_captured('dad_tasks:kill_user', victim.id.to_s, stdin: "maybe\ny\n")
      expect(out).to include("Crosshairs locked on User #{victim.id} - victim (Vic)", 'Proceed? (y/n)',
                             'Destroying 1 awards...', 'Destroying 1 challenge entries...',
                             'Updating 1 challenges...', 'Destroying 1 comments...',
                             'Destroying 1 notifications...', 'Destroying 1 submissions...',
                             'Destroying 1 participations...', 'Destroying 1 site ban records...',
                             'Executing Vic.')
      expect(out.scan('Proceed? (y/n)').size).to eq(2)
      expect(User.exists?(victim.id)).to eq(false)
      expect(challenge.reload).to have_attributes(creator_id: nil, is_site_challenge: true)
      expect(Submission.where(user_id: victim.id)).to be_empty
      expect(UserSession.where(user_id: victim.id)).to be_empty
    end

    it 'aborts on n' do
      populate(victim)
      out = run_captured('dad_tasks:kill_user', victim.id.to_s, stdin: "n\n")
      expect(out).to end_with("Exiting...\n")
      expect(User.exists?(victim.id)).to eq(true)
      expect(Submission.where(user_id: victim.id).count).to eq(1)
    end

    it 'does nothing without a user id' do
      expect(run_captured('dad_tasks:kill_user')).to eq('')
    end

    it 'cannot destroy a user marked for death, but strips their content' do
      victim.update_column(:marked_for_death, true)
      populate(victim)
      run_captured('dad_tasks:kill_user', victim.id.to_s, stdin: "y\n")
      expect(User.exists?(victim.id)).to eq(true)
      expect(Submission.where(user_id: victim.id)).to be_empty
      expect(Participation.where(user_id: victim.id)).to be_empty
    end

    it 'crashes for a missing user after confirmation' do
      # PINNED BUG: after "User is missing or deleted." and confirmation the task calls
      # nil.invalidate_sessions -> NoMethodError.
      expect { run_captured('dad_tasks:kill_user', '999999', stdin: "y\n") }.to raise_error(NoMethodError)
    end
  end
end
