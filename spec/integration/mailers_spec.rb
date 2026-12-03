# frozen_string_literal: true

# Characterization specs for UserMailer content, built through the User model
# methods that send them (and through the request flows that call those).
RSpec.describe 'User mailer' do
  let!(:user) { create(:user, name: 'mailee', display_name: 'Mail Person', email: 'Mailee@Example.com') }

  def html_part(mail)
    mail.html_part.body.decoded
  end

  def text_part(mail)
    mail.text_part.body.decoded
  end

  describe 'email verification' do
    it 'is sent by User#send_email_verification with a working link' do
      expect { user.send_email_verification }.to change { mail_deliveries.size }.by(1)
      mail = mail_deliveries.last
      expect(mail.from).to eq(['noreply@dad.gallery'])
      expect(mail[:from].value).to eq('Do Art Daily <noreply@dad.gallery>')
      expect(mail.to).to eq(['mailee@example.com'])
      expect(mail.subject).to eq('Mail Person, please verify your email address for Do Art Daily')
      expect(mail).to be_multipart

      html = html_part(mail)
      text = text_part(mail)
      link = %r{http://localhost:3000/users/#{user.id}/email_verification/([A-Za-z0-9_\-]+)}
      expect(html).to match(link)
      expect(text).to match(link)
      expect(Nokogiri::HTML(html).at_css('a').text).to eq('Confirm your email address')
      expect(Nokogiri::HTML(html).text.squish).to include('Email verification', 'This link will expire in one day.')
      expect(text).to include("To confirm your email address:\n", 'This link will expire in one day.')

      token = text[link, 1]
      expect(html[link, 1]).to eq(token)
      expect(user.reload.email_verification_correct?(token)).to be(true)
      expect(user.email_pending_verification).to eq('mailee@example.com')
    end
  end

  describe 'password reset' do
    it 'is sent by User#send_password_reset_email after create_reset_digest' do
      user.create_reset_digest
      expect { user.send_password_reset_email }.to change { mail_deliveries.size }.by(1)
      mail = mail_deliveries.last
      expect(mail.from).to eq(['noreply@dad.gallery'])
      expect(mail.to).to eq(['mailee@example.com'])
      expect(mail.subject).to eq('Do Art Daily - Password Reset')

      expected = "http://localhost:3000/password_resets/#{user.reset_token}/edit?email=mailee%40example.com"
      expect(html_part(mail)).to include(expected.gsub('&', '&amp;'))
      expect(text_part(mail)).to include(expected)
      expect(Nokogiri::HTML(html_part(mail)).at_css('a').text).to eq('Reset password')
      expect(text_part(mail)).to include('To reset your password click the link below:', 'This link will expire in two hours.')
    end

    it 'is sent by POST /password_resets' do
      post '/password_resets', params: { password_reset: { email: 'MAILEE@example.com' } }
      expect(response).to redirect_to('http://www.example.com/')
      expect(flash[:info]).to eq('Email sent with password reset instructions')
      expect(mail_deliveries.size).to eq(1)
      expect(mail_deliveries.last.subject).to eq('Do Art Daily - Password Reset')
      expect(text_part(mail_deliveries.last)).to match(%r{/password_resets/[A-Za-z0-9_\-]+/edit\?email=mailee%40example\.com})
    end

    it 'does not send for an unknown email' do
      post '/password_resets', params: { password_reset: { email: 'nobody@example.com' } }
      expect(response).to have_http_status(:ok)
      expect(page_text).to include('Email address not found')
      expect(mail_deliveries).to be_empty
    end
  end
end
