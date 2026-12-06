import_css "./post_link.module.css", as: PostLinkStyles

module PostLink
  def self.render(post:)
    <li class={PostLinkStyles.item}>
      <a href={Facet.path("/posts/[id]", params: { id: post.id })}>
        <span>{post.title}</span>
        <span aria-hidden="true">↗</span>
      </a>
    </li>
  end
end
