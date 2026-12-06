import_css "./welcome.mail.css", as: WelcomeStyles

module WelcomeMail
  def self.render
    <div>
      <h1 style={WelcomeStyles.heading}>Welcome to Posts!</h1>
      <p style={WelcomeStyles.body}>Your author account is ready.</p>
    </div>
  end
end
