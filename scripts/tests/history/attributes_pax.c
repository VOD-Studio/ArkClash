// Linux 的 tar 把扩展属性放在 PAX 头里。将夹具携带的 AppleDouble 交给
// libarchive 的 Mac 元数据接口，由它生成伴随成员，不在输入目录创建副本。
#include <archive.h>
#include <archive_entry.h>
#include <err.h>
#include <string.h>
#include <unistd.h>

static void check(struct archive *archive, int result)
{
    if (result != ARCHIVE_OK) {
        errx(1, "libarchive: %s", archive_error_string(archive));
    }
}

int main(void)
{
    struct archive *reader = archive_read_new();
    struct archive *writer = archive_write_new();
    check(reader, archive_read_support_filter_gzip(reader));
    check(reader, archive_read_support_format_tar(reader));
    check(reader, archive_read_open_fd(reader, STDIN_FILENO, 8192));
    check(writer, archive_write_set_format_pax_restricted(writer));
    check(writer, archive_write_add_filter_gzip(writer));
    check(writer, archive_write_open_fd(writer, STDOUT_FILENO));

    struct archive_entry *entry;
    int status;
    while ((status = archive_read_next_header(reader, &entry)) != ARCHIVE_EOF) {
        check(reader, status);
        const char *name;
        const void *value;
        size_t length;
        archive_entry_xattr_reset(entry);
        while (archive_entry_xattr_next(entry, &name, &value, &length) == ARCHIVE_OK) {
            if (strcmp(name, "user.AppleDouble") == 0) {
                archive_entry_copy_mac_metadata(entry, value, length);
            }
        }
        archive_entry_xattr_clear(entry);
        check(writer, archive_write_header(writer, entry));
        char buffer[8192];
        la_ssize_t size;
        while ((size = archive_read_data(reader, buffer, sizeof(buffer))) > 0) {
            if (archive_write_data(writer, buffer, size) != size) {
                errx(1, "无法完整写入 %s", archive_entry_pathname(entry));
            }
        }
        if (size < 0) {
            errx(1, "无法读取 %s", archive_entry_pathname(entry));
        }
    }
    check(reader, archive_read_close(reader));
    check(writer, archive_write_close(writer));
    archive_read_free(reader);
    archive_write_free(writer);
    return 0;
}
