import_css "./post_link.module.css", as: PostLinkStyles

module PostLink
  def self.render(post:)
    <li class={PostLinkStyles.item}>
      <Link to="/posts/[id]" params={{ id: post.id }}>
        <span>{post.title}</span>
        <span aria-hidden="true">↗</span>
      </Link>
    </li>
  end
end
