# frozen_string_literal: true

# Characterization specs for ModeratorApplicationsController. Time is frozen at
# 2022-07-15 12:00 UTC. Applications are "open" when MODERATOR_APPLICATIONS_DEADLINE
# parses to a date strictly after today.
RSpec.describe 'Moderator applications' do
  def open_env = { 'MODERATOR_APPLICATIONS_DEADLINE' => '2022-08-01' }
  def closed_today_env = { 'MODERATOR_APPLICATIONS_DEADLINE' => '2022-07-15' }
  def unset_env = { 'MODERATOR_APPLICATIONS_DEADLINE' => nil }

  let(:applicant) { create(:user, name: 'applicant') }
  let(:other) { create(:user, name: 'other') }
  let(:admin) { admin_user(name: 'boss') }

  def doc
    Nokogiri::HTML(response.body)
  end

  def app_params(**overrides)
    {
      moderator_application: {
        at_least_18_years_old: '1',
        time_zone: 'Eastern Time (US & Canada)',
        active_hours: 'Evenings',
        why_mod: 'I care',
        past_experience: 'Some',
        how_long: 'Years',
        why_dad: 'Community',
        anything_else: ''
      }.merge(overrides)
    }
  end

  around do |example|
    with_env(open_env) { example.run }
  end

  describe 'GET /moderator_applications' do
    it 'requires login' do
      get '/moderator_applications'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'requires verification' do
      log_in_as(create(:user, verified: false))
      get '/moderator_applications'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to verify your email address')
    end

    it 'redirects a non-applicant to new' do
      log_in_as(applicant)
      get '/moderator_applications'
      expect(response).to redirect_to('/moderator_applications/new')
    end

    it 'redirects an applicant to their application' do
      mod_app = create(:moderator_application, user: applicant)
      log_in_as(applicant)
      get '/moderator_applications'
      expect(response).to redirect_to("/moderator_applications/#{mod_app.id}")
    end

    it 'redirects even when applications are closed (index has no deadline check)' do
      log_in_as(applicant)
      with_env(unset_env) { get '/moderator_applications' }
      expect(response).to redirect_to('/moderator_applications/new')
    end

    it 'lists all applications newest first for admins, with last-updated only if modified' do
      first = create(:moderator_application, user: applicant, created_at: Time.utc(2022, 7, 1, 9, 5))
      second = create(:moderator_application, user: other, created_at: Time.utc(2022, 7, 2, 10, 0))
      first.update_columns(updated_at: Time.utc(2022, 7, 3, 11, 30))
      second.update_columns(updated_at: second.created_at)
      log_in_as(admin)
      with_env(unset_env) { get '/moderator_applications' }
      expect(response).to have_http_status(:ok)
      rows = doc.css('tbody tr').map { |tr| tr.css('td').map { |td| td.text.squish } }
      expect(rows).to eq([
                           ['other', 'Jul 2, 2022 at 10:00'],
                           ['applicant', 'Jul 1, 2022 at 09:05', 'Jul 3, 2022 at 11:30']
                         ])
    end
  end

  describe 'GET /moderator_applications/new' do
    it 'renders the form while open' do
      log_in_as(applicant)
      get '/moderator_applications/new'
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('New Moderator Application', 'Moderator Responsibilities',
                                   'Are you at least 18 years of age?')
    end

    it 'is unauthorized when the deadline is today' do
      log_in_as(applicant)
      with_env(closed_today_env) { get '/moderator_applications/new' }
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    it 'is unauthorized when the deadline is unset' do
      log_in_as(applicant)
      with_env(unset_env) { get '/moderator_applications/new' }
      expect(response).to have_http_status(:forbidden)
    end

    it 'lets admins bypass the deadline' do
      log_in_as(admin)
      with_env(unset_env) { get '/moderator_applications/new' }
      expect(response).to have_http_status(:ok)
    end

    it 'redirects existing applicants to edit' do
      mod_app = create(:moderator_application, user: applicant)
      log_in_as(applicant)
      get '/moderator_applications/new'
      expect(response).to redirect_to("/moderator_applications/#{mod_app.id}/edit")
    end

    it 'requires login' do
      get '/moderator_applications/new'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'crashes on an unparseable deadline' do
      log_in_as(applicant)
      # PINNED BUG: applications_open? does Date.parse(ENV value) without rescue.
      expect { with_env('MODERATOR_APPLICATIONS_DEADLINE' => 'soon') { get '/moderator_applications/new' } }
        .to raise_error(Date::Error)
    end
  end

  describe 'POST /moderator_applications' do
    before { log_in_as(applicant) }

    it 'creates and 303-redirects to the application' do
      expect { post '/moderator_applications', params: app_params }.to change(ModeratorApplication, :count).by(1)
      mod_app = ModeratorApplication.last
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to("/moderator_applications/#{mod_app.id}")
      expect(mod_app.user_id).to eq(applicant.id)
      expect(mod_app.time_zone).to eq('Eastern Time (US & Canada)')
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("applicant's Moderator Application", '(GMT-05:00) Eastern Time (US & Canada)',
                                   'Evenings', 'I care', 'Community')
      expect(page_text).not_to include('Is there anything else')
    end

    it 'requires the age box to be checked' do
      expect { post '/moderator_applications', params: app_params(at_least_18_years_old: '0') }
        .not_to change(ModeratorApplication, :count)
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('1 error prohibited this application from being submitted:',
                                   'You must be at least 18 years old to apply to be a moderator.')
    end

    it 'treats a missing age box as accepted' do
      params = app_params
      params[:moderator_application].delete(:at_least_18_years_old)
      expect { post '/moderator_applications', params: params }.to change(ModeratorApplication, :count).by(1)
    end

    it 'rejects an invalid time zone' do
      post '/moderator_applications', params: app_params(time_zone: 'Mars/Olympus')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('You must supply a valid time zone.')
      expect(ModeratorApplication.count).to eq(0)
    end

    it 'rejects a blank time zone' do
      post '/moderator_applications', params: app_params(time_zone: '')
      expect(response).to have_http_status(:ok)
      # Only the first message per attribute is listed: the (default) presence message.
      expect(page_text).to include("prohibited this application from being submitted:can't be blank")
      expect(page_text).not_to include('You must supply a valid time zone.')
      expect(ModeratorApplication.count).to eq(0)
    end

    it 'reports missing answers and over-long answers' do
      post '/moderator_applications', params: app_params(why_mod: '', anything_else: 'x' * 2001)
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('2 errors prohibited this application from being submitted:',
                                   'You must explain why you should become a moderator.',
                                   'This is not the place for your life story.')
    end

    it 'redirects to edit if the user already applied' do
      mod_app = create(:moderator_application, user: applicant)
      post '/moderator_applications', params: app_params
      expect(response).to redirect_to("/moderator_applications/#{mod_app.id}/edit")
      expect(ModeratorApplication.count).to eq(1)
    end

    it 'is unauthorized when closed' do
      with_env(unset_env) { post '/moderator_applications', params: app_params }
      expect(response).to have_http_status(:forbidden)
      expect(ModeratorApplication.count).to eq(0)
    end
  end

  describe 'show / edit / update / destroy' do
    let!(:mod_app) { create(:moderator_application, user: applicant, anything_else: 'More info') }

    it 'shows the application to its owner with edit/delete controls' do
      log_in_as(applicant)
      get "/moderator_applications/#{mod_app.id}"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('(GMT-08:00) Pacific Time (US & Canada)', 'Is there anything else', 'More info')
      expect(doc.css('a').map { |a| a['href'] }).to include("/moderator_applications/#{mod_app.id}/edit")
    end

    it 'shows any application to admins even when closed' do
      log_in_as(admin)
      with_env(unset_env) { get "/moderator_applications/#{mod_app.id}" }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include("applicant's Moderator Application")
      expect(doc.css('a').map { |a| a['href'] }).not_to include("/moderator_applications/#{mod_app.id}/edit")
    end

    it 'hides the application from other users' do
      log_in_as(other)
      get "/moderator_applications/#{mod_app.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    it 'hides the application from its owner when closed' do
      log_in_as(applicant)
      with_env(unset_env) { get "/moderator_applications/#{mod_app.id}" }
      expect(response).to have_http_status(:forbidden)
    end

    it 'requires login for an existing application' do
      get "/moderator_applications/#{mod_app.id}"
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include('you need to log in')
    end

    it 'crashes for a missing application when logged out' do
      # PINNED BUG: set_application runs before ensure_authenticated and calls
      # current_user.is_admin on nil when the id is not found.
      expect { get '/moderator_applications/999999' }.to raise_error(NoMethodError)
    end

    it 'renders unauthorized for a missing application as a normal user' do
      log_in_as(other)
      get '/moderator_applications/999999'
      expect(response).to have_http_status(:forbidden)
      expect(page_text).to include("you're not allowed to do that")
    end

    it 'renders 404 for a missing application as an admin' do
      log_in_as(admin)
      # FIXED BUG (upgrade): render_not_found used Rails.root.join('/public/404.html'), an absolute
      # path that raised ArgumentError (500). It now serves public/404.html with a 404.
      get '/moderator_applications/999999'
      expect(response).to have_http_status(:not_found)
      expect(response.body).to include("The page you were looking for doesn't exist.")
    end

    it 'renders the edit form for the owner' do
      log_in_as(applicant)
      get "/moderator_applications/#{mod_app.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Edit Moderator Application')
      expect(doc.at_css('input[type=checkbox][name="moderator_application[at_least_18_years_old]"]')['checked']).to be_present
    end

    it 'forbids edit for admins who are not the owner' do
      log_in_as(admin)
      get "/moderator_applications/#{mod_app.id}/edit"
      expect(response).to have_http_status(:forbidden)
    end

    it 'updates and 303-redirects' do
      log_in_as(applicant)
      patch "/moderator_applications/#{mod_app.id}", params: app_params(why_mod: 'Changed mind')
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to("/moderator_applications/#{mod_app.id}")
      expect(mod_app.reload.why_mod).to eq('Changed mind')
    end

    it 're-renders the *new* template on a failed update' do
      log_in_as(applicant)
      patch "/moderator_applications/#{mod_app.id}", params: app_params(why_dad: '')
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('New Moderator Application', 'You must explain what DAD means to you.')
      expect(mod_app.reload.why_dad).to eq('Placeholder')
    end

    it 'forbids updates by other users' do
      log_in_as(other)
      patch "/moderator_applications/#{mod_app.id}", params: app_params(why_mod: 'hijack')
      expect(response).to have_http_status(:forbidden)
      expect(mod_app.reload.why_mod).to eq('Placeholder')
    end

    it 'forbids updates when closed' do
      log_in_as(applicant)
      with_env(unset_env) { patch "/moderator_applications/#{mod_app.id}", params: app_params(why_mod: 'late') }
      expect(response).to have_http_status(:forbidden)
      expect(mod_app.reload.why_mod).to eq('Placeholder')
    end

    it 'lets the owner destroy and redirects home' do
      log_in_as(applicant)
      delete "/moderator_applications/#{mod_app.id}"
      expect(response).to redirect_to('http://www.example.com/')
      expect(ModeratorApplication.exists?(mod_app.id)).to be(false)
    end

    it 'forbids admins from destroying other applications' do
      log_in_as(admin)
      delete "/moderator_applications/#{mod_app.id}"
      expect(response).to have_http_status(:forbidden)
      expect(ModeratorApplication.exists?(mod_app.id)).to be(true)
    end

    it 'redirects an admin to the index after destroying their own application' do
      own = create(:moderator_application, user: admin)
      log_in_as(admin)
      with_env(unset_env) { delete "/moderator_applications/#{own.id}" }
      expect(response).to redirect_to('/moderator_applications')
      expect(ModeratorApplication.exists?(own.id)).to be(false)
    end
  end
end
