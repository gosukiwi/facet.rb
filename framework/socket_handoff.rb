# frozen_string_literal: false

module HTTP
  # Transfers accepted socket descriptors to worker processes.
  module SocketHandoff
    FD = 3
    READY = 'R'.freeze

    if RUBY_ENGINE == 'spinel'
      # A one-byte message transfers ownership of one accepted socket. The
      # supervisor closes its copy after sendmsg has accepted the message.
      ffi_source <<~C
        #include <sys/socket.h>
        #include <sys/uio.h>
        #include <errno.h>
        #include <fcntl.h>
        #include <string.h>
        #include <unistd.h>

        int facet_prepare_handoff_channel(int channel) {
        #if defined(SO_NOSIGPIPE) && !defined(MSG_NOSIGNAL)
          int enabled = 1;
          return setsockopt(channel, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
        #else
          (void)channel;
          return 0;
        #endif
        }

        int facet_send_client_socket(int channel, int client) {
          union { struct cmsghdr align; char data[CMSG_SPACE(sizeof(int))]; } control = {0};
          char byte = 'C';
          struct iovec iov = { &byte, 1 };
          struct msghdr message = {0};
          message.msg_iov = &iov;
          message.msg_iovlen = 1;
          message.msg_control = control.data;
          message.msg_controllen = sizeof(control.data);
          struct cmsghdr *header = CMSG_FIRSTHDR(&message);
          header->cmsg_level = SOL_SOCKET;
          header->cmsg_type = SCM_RIGHTS;
          header->cmsg_len = CMSG_LEN(sizeof(int));
          memcpy(CMSG_DATA(header), &client, sizeof(client));

          int flags = MSG_DONTWAIT;
        #ifdef MSG_NOSIGNAL
          flags |= MSG_NOSIGNAL;
        #endif
          ssize_t sent;
          do { sent = sendmsg(channel, &message, flags); } while (sent < 0 && errno == EINTR);
          if (sent == 1) return 1;
          if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
          return -1;
        }

        int facet_receive_client_socket(int channel) {
          union { struct cmsghdr align; char data[CMSG_SPACE(sizeof(int))]; } control;
          char byte;
          struct iovec iov = { &byte, 1 };
          struct msghdr message = {0};
          message.msg_iov = &iov;
          message.msg_iovlen = 1;
          message.msg_control = control.data;
          message.msg_controllen = sizeof(control.data);

          int flags = MSG_DONTWAIT;
        #ifdef MSG_CMSG_CLOEXEC
          flags |= MSG_CMSG_CLOEXEC;
        #endif
          ssize_t received;
          do { received = recvmsg(channel, &message, flags); } while (received < 0 && errno == EINTR);
          if (received < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return -1;
          if (received == 0) return -2;
          if (received < 0) return -3;

          int client = -1;
          int valid = byte == 'C' && !(message.msg_flags & (MSG_CTRUNC | MSG_TRUNC));
          for (struct cmsghdr *header = CMSG_FIRSTHDR(&message); header;
               header = CMSG_NXTHDR(&message, header)) {
            size_t remaining = message.msg_controllen - ((char *)header - control.data);
            if (header->cmsg_len < CMSG_LEN(0) || header->cmsg_len > remaining) {
              valid = 0;
              break;
            }
            if (header->cmsg_level != SOL_SOCKET || header->cmsg_type != SCM_RIGHTS) {
              valid = 0;
              continue;
            }
            size_t payload = header->cmsg_len - CMSG_LEN(0);
            for (size_t offset = 0; offset + sizeof(int) <= payload; offset += sizeof(int)) {
              int fd;
              memcpy(&fd, CMSG_DATA(header) + offset, sizeof(fd));
              if (client < 0) {
                client = fd;
              } else {
                close(fd);
                valid = 0;
              }
            }
            if (payload != sizeof(int)) valid = 0;
          }
          if (client < 0) return -3;
        #ifndef MSG_CMSG_CLOEXEC
          if (valid && fcntl(client, F_SETFD, FD_CLOEXEC) < 0) valid = 0;
        #endif
          if (valid) return client;

          close(client);
          return -3;
        }
      C
      ffi_func :facet_prepare_handoff_channel, [:int], :int
      ffi_func :facet_send_client_socket, %i[int int], :int
      ffi_func :facet_receive_client_socket, [:int], :int
    end
  end
end
