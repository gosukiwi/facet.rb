module Validate
  def self.post(request)
    if request.form["title"] == "delay"
      sleep(5)
      return Response.json({"error" => "Delayed"}, 422)
    end
    if request.form["title"].to_s.empty?
      Response.json({"error" => "Title is required"}, 422)
    else
      Response.json({"ok" => true}, 200)
    end
  end
end
