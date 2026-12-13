module IsolatedRoutes
  def self.get(request)
    values = request.operations.execute("SELECT body FROM messages ORDER BY rowid").map { |row| row[0] }
    Response.text(ENV.fetch("OAUTH_CLIENT_ID", "default") + ":" + values.join(","))
  end

  def self.post(request)
    request.operations.execute("INSERT INTO messages VALUES (?)", [request.form["body"]])
    Response.text("saved")
  end
end
