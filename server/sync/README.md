# Arion sync server

Keeps an encrypted copy of your library, so that your devices sync even when
they are never on at the same time or on the same Wi-Fi. Arion works without
it: devices on one Wi-Fi sync by themselves.

One server can serve several people. Each has their own library, which neither
the others nor you as the host can read.

## What you need

- Web space with PHP 7.4 or newer and **https**. No database.
- In your own network, such as on a NAS, plain http works too.

## Setting it up

1. Open `config.php` and set a password of at least 10 characters.
2. Upload `index.php` and `config.php` to a folder of their own, such as
   `arion`. PHP must be allowed to write in that folder.
3. Open the folder’s address in a browser, such as
   `https://example.com/arion/`, and sign in.
4. Make an invite code, one for each person.
5. In Arion, open **Sync** → **Use a server**, and enter the address and the
   code. Write down the recovery code Arion shows you.

Your other devices join by themselves when you pair them over Wi-Fi (**Show a
code**). One that isn’t nearby joins with the address and the recovery code.

**Check one thing:** `https://example.com/arion/data/invites.json` must not show
anything. On Apache the server sees to that itself. With nginx, or if the file
does show, set `data` in `config.php` to a folder outside the web space. Nothing
in there can be read without your devices, but it is nobody’s business.

With Docker, in a folder that holds both files:

```sh
docker run -d --name arion-sync --restart unless-stopped -p 8080:80 \
  -v "$PWD:/var/www/html" php:8.3-apache
```

The folder must be writable for the user `www-data`. For use outside your
network, put it behind something that adds https.

## Good to know

- **What the host can see:** the name given to an invite, how much somebody
  stores, when and from which address their devices sync. Nothing else.
- **What isn’t stored:** music files. They only go over Wi-Fi.
- **Room:** each person gets 100 MB (`room` in `config.php`). A library rarely
  needs more than a few; playlist covers take the most.
- **Losing the server** loses nothing: every device has the whole library.
- **Losing all devices:** the recovery code brings the library back. Without it
  nobody can, the host included.
- **Removing a device** gives the others a new key and a new recovery code. The
  removed one keeps what it has and gets nothing new.
- **Updating:** replace `index.php`, keep `config.php` and `data`.
