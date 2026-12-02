# Privacy page: draft for Sync

The draft that became the Sync section of `website/public/privacy/index.html`, published 3 Dec 2026. Kept for
the questions and the sources below. Josh's answers: accounts are for people aged 16 and over, synced data is
kept until the account is deleted, and he is the only person with access. Encryption where it is kept was
checked against Cloudflare's Durable Objects data security page on 3 Dec 2026. The legal read (question 5) has
not been done.

Sync is optional, and the page should keep saying what is true for someone who never signs in. So this draft
adds one section and corrects the six sentences elsewhere that Sync makes untrue.

## Questions for Josh before this is published

1. **Who can read synced data?** The draft says "we can read it" and that you are the only person with access.
   Confirm that is true of the Cloudflare and Clerk accounts.
2. **Accounts nobody uses.** The draft says synced data is kept until you delete the account. If you would rather
   delete accounts after a long time unused (say two years), say so and the text and the server need to match.
3. **Where it is stored.** Cloudflare decides where a Durable Object lives, usually near where the account was
   first used. The draft says so in plain words rather than naming a country.
4. **Clerk's emails.** Sign-in codes are sent by Clerk through its email provider. The draft names Clerk only.
5. **Legal check.** Storing readable browsing history for people is a bigger step than anything on the current
   page. Worth a read by someone qualified before release, particularly for EU and UK users.

## Sentences on the current page that change

| Where | Now | Draft |
|---|---|---|
| Lead | Browsa doesn't collect your personal data. It has no accounts, no analytics and no advertising, and we can't see what you browse. Your browsing data stays on your device. | Browsa doesn't collect your personal data unless you turn on Sync. It has no analytics and no advertising. Without Sync there is no account, we can't see what you browse, and your browsing data stays on your device. <a href="#sync">Sync</a> is optional and changes that for the things it syncs. |
| What we collect, first paragraph | Nothing that identifies you. We don't run servers that receive your browsing, your searches or anything you type. | Nothing, unless you sign in to <a href="#sync">Sync</a>. Without Sync, we don't run servers that receive your browsing, your searches or anything you type. |
| What stays on your device, after the list | We never receive any of this. | We never receive any of this unless you sign in to <a href="#sync">Sync</a>, which sends the first two items to our server. |
| Keeping and deleting your data, last sentence | We hold no copy of your data, so there's nothing for us to delete or give you. | Unless you use <a href="#sync">Sync</a>, we hold no copy of your data, so there's nothing for us to delete or give you. |
| Children | …and we don't knowingly collect anything from anyone, of any age. | …and we don't knowingly collect anything from children. Sync accounts are for people aged 16 and over. *(Josh: pick the age; 13 and 16 are the usual lines.)* |
| Browsa for Mac, Where your data is kept | Nothing is synced between your devices, and Browsa doesn't use iCloud. | Nothing is synced between your devices unless you sign in to <a href="#sync">Sync</a>, and Browsa doesn't use iCloud. |

Also update "Last updated" at the top.

## New section, to go after "Private tabs"

```html
<h2 id="sync">Sync</h2>
<p>Sync is optional and off until you sign in. It keeps your Spaces, tabs, favourites and history the same on your iPhone, iPad and Mac. If you never sign in, nothing in this section applies to you and nothing is sent.</p>

<h3>What Sync stores</h3>
<p>When you sign in, Browsa sends these to our sync server, and keeps them there so your other devices can fetch them:</p>
<ul>
  <li>Your Spaces, and the tabs in them: each tab's web address and title, whether it's pinned, and its folder</li>
  <li>Your favourites, saved pages and archived tabs</li>
  <li>Your browsing history: the addresses and titles of pages you visit, and when</li>
  <li>A few settings, such as your search engine and how long tabs stay before they're archived</li>
  <li>The email address you signed in with</li>
</ul>
<p>We can read what the server stores. It is encrypted on its way to the server and where it is kept, but it is not end-to-end encrypted, so it is not hidden from us. We don't look at it, analyse it, sell it or share it, and we don't use it for anything except syncing your devices. Joshua Orr is the only person with access to the server.</p>

<h3>What Sync never sends</h3>
<ul>
  <li>Passwords, website sign-ins, cookies and other data that websites store</li>
  <li>Private tabs</li>
  <li>Pages on your own computer or network, such as localhost</li>
  <li>Extensions and their pages, and the Mac's Agent space</li>
  <li>Downloads, tab thumbnails, and what a page looked like or what you typed into it</li>
</ul>

<h3>Who else is involved</h3>
<div class="table">
  <table>
    <thead><tr><th scope="col">Goes to</th><th scope="col">What they receive</th><th scope="col">When</th><th scope="col">Your control</th></tr></thead>
    <tbody>
      <tr>
        <th scope="row">sync.browsa.app, our sync server, hosted by <a href="https://www.cloudflare.com/privacypolicy/">Cloudflare</a></th>
        <td>Everything listed under What Sync stores, and your IP address</td>
        <td>While you're signed in: when your tabs change, and your history every few minutes</td>
        <td>Sign out, or delete your account</td>
      </tr>
      <tr>
        <th scope="row"><a href="https://clerk.com/legal/privacy">Clerk</a>, which runs sign-in for us at clerk.browsa.app</th>
        <td>Your email address, your IP address and details of the device you sign in from. Clerk emails you the sign-in code. It never receives your tabs or history.</td>
        <td>When you sign in, and from time to time to keep you signed in</td>
        <td>Sign out, or delete your account</td>
      </tr>
    </tbody>
  </table>
</div>
<p>There is no password. You sign in with a code sent to your email address.</p>

<h3>Signing out and deleting</h3>
<p>Signing out stops Sync on that device. Everything stays on the device, and the copy on the server stays too, for your other devices.</p>
<p>Delete Account, in Settings &gt; Sync, deletes your account and everything the server stores for it. It asks for a code from your email first. Your tabs and history stay on your devices, which are signed out. Clearing your history in Settings while signed in clears it on the server and on your other devices as well.</p>
<p>We keep what Sync stores until you delete your account. The server keeps short technical logs of errors, which don't contain your tabs or history. Cloudflare places the server's storage in one of its data centres, usually near where you first signed in, which may be outside your country.</p>
<p>To get a copy of what the server holds for you, or to have it deleted without the app, email <a href="mailto:hello@orriginal.me">hello@orriginal.me</a> from the address you signed in with.</p>
```

## Where each statement comes from

- What syncs and what doesn't: `Packages/BrowserKit/Sources/Sync/Exclusions.swift` and `docs/sync.md`.
- "Encrypted where it is kept": Cloudflare encrypts Durable Object storage at rest. Not checked against
  Cloudflare's current documentation while writing this; check before publishing.
- Server logs: every `console` line in `sync/src` writes an error code or message, never a record.
- Delete Account: run end to end on staging on 1 Dec 2026.
- Clerk "details of the device": Clerk records the client and session; its exact list is in its own policy.
