require_relative "../../../components/post_detail.rbx"

module PostDetailPage
  def self.render(request)
    author_id = request.session.fetch("author_id", 0)
    post = request.operations.posts.find_post(request.params.fetch("id"), author_id)
    return nil if post.nil?

    notice = request.flash.fetch(:notice, nil)
    PostDetail.render(post: post, owner: post.owned_by?(author_id), error: "", title: post.title, body: post.body, notice: notice)
  end
end
