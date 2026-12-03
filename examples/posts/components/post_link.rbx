module PostLink
  def self.render(post:)
    <li><a href={"/posts/#{post.id}"}>{post.title}</a></li>
  end
end
