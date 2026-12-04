module SessionCookie
  def self.redirect(token, lifetime)
    Response.redirect("/account").with_cookie("session=#{token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=#{lifetime}")
  end
end
