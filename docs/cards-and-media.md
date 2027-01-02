# Cards and video playback

## Cards for posts, videos and code

An image link to one of these, alone on its line, shows as a card in Rendered
view. `RET` or a click on the card opens the address in the browser.

| Link | Card |
|---|---|
| `![](https://x.com/name/status/123)` | The post on X: author, text, pictures and date |
| `![](https://www.youtube.com/watch?v=ID)`, `![](https://youtu.be/ID)` | The video on YouTube: title, channel and a small still picture |
| `![](https://github.com/owner/repo/blob/main/file.el#L10-L20)` | Those lines of the file on GitHub, highlighted. Without lines, the first 40 |

![YouTube, X and GitHub cards rendered inline in Rendered view](images/media-cards.png)

*YouTube, X and GitHub links rendered as cards in Rendered view.*

Obsidian shows the first two as the post and the video, and the third as a
broken image.

What a card shows is fetched once, in the background, and kept as files. Until
it arrives, and if it cannot be fetched, the line shows as a link. A card that
could not be fetched is asked for again when the note is rendered a minute
later or more.

| Where the note is | Where the files are kept |
|---|---|
| In the [workspace](workspace.md) | `assets/` at the top of the workspace |
| Anywhere else | `cards/` below `md-render-cache-directory` |

The files are named after the site and the item, whichever note refers to it:

| File | Holds |
|---|---|
| `x-123.json` | Author, date and text of the post numbered 123 |
| `x-123-1.png`, `x-123-2.jpg` | Its pictures, four at most. A video in a post is kept as its still picture |
| `youtube-ID.json`, `youtube-ID-1.jpg` | Channel and title of the video, and its still picture |
| `github-repo-1a2b3c4d.json` | The lines of the file. The last part stands for the address |

A file that exists is never written over, and the note itself is not changed.
To fetch a card again, delete its files. Lines of a branch, such as `main`,
are kept as they were when fetched; link to a commit to say which lines you
mean.

| Option | Default | Purpose |
|--------|---------|---------|
| `md-card-directory` | `"assets"` | The directory in the workspace. Its name must not start with a dot |
| `md-card-fetch` | `t` | Fetch cards that are not saved yet. With `nil`, only saved cards show |

Fetching sends the address of a post to `api.fxtwitter.com`, a service that is
not run by X, and its pictures are then fetched from X. If that service fails,
the text alone is asked of `publish.x.com`; such a card is shown but not
saved. A video is asked of `www.youtube.com` and a file of
`raw.githubusercontent.com`. Files in private repositories cannot be fetched.

## Play videos and note their times

With [mpv](https://mpv.io) and yt-dlp installed, `RET` or a click on a link to
a YouTube video, or on its card, plays the video in mpv instead of opening the
browser. The first video takes a few seconds to appear. Without mpv, or with
`md-video-command` set to `nil`, the link opens in the browser.

| Command | Does |
|---|---|
| `M-x md-video-insert-time` | Insert a link to the moment being shown, such as `[12:34](https://youtu.be/ID?t=754)` |
| `M-x md-video-pause` | Pause the video, or let it go on |

Following such a link plays the video from that moment; if the video is
already playing, the player only moves there. The links are ordinary YouTube
addresses, so they work in a browser and in Obsidian as well. Neither command
has a key; bind the ones you use. Moving the player and asking it for the time
need Unix sockets, so on Windows a link only starts the video.
