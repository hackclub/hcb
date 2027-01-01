/* global Turbo */

import { Controller } from '@hotwired/stimulus'
import { debounce } from 'lodash/function'
import { Editor } from '@tiptap/core'
import StarterKit from '@tiptap/starter-kit'
import Underline from '@tiptap/extension-underline'
import Placeholder from '@tiptap/extension-placeholder'
import Link from '@tiptap/extension-link'
import Image from '@tiptap/extension-image'
import { mountReactNode } from './tiptap/mount_react_node'

import csrf from '../common/csrf'
import showConfirm from '../confirm'
import { DonationGoalNode } from './tiptap/nodes/donation_goal_node'
import { HcbCodeNode } from './tiptap/nodes/hcb_code_node'
import { DonationSummaryNode } from './tiptap/nodes/donation_summary_node'
import { TopMerchantsNode } from './tiptap/nodes/top_merchants_node'
import { TopCategoriesNode } from './tiptap/nodes/top_categories_node'
import { TopTagsNode } from './tiptap/nodes/top_tags_node'
import { TopUsersNode } from './tiptap/nodes/top_users_node'

export default class extends Controller {
  static targets = ['editor', 'form', 'contentInput', 'autosaveInput']
  static values = {
    content: String,
    announcementId: Number,
    autosave: Boolean,
    followers: Number,
    published: Boolean,
    labelledBy: String,
  }

  editor = null

  connect() {
    const debouncedSubmit = debounce(this.submit.bind(this), 1000, {
      leading: true,
    })

    let content
    if (this.hasContentValue) {
      content = JSON.parse(this.contentValue)
    } else {
      content = {
        type: 'doc',
        content: [
          {
            type: 'paragraph',
          },
        ],
      }
    }

    this.editor = new Editor({
      element: this.editorTarget,
      extensions: [
        StarterKit.configure({
          heading: {
            levels: [1, 2, 3],
          },
        }),
        Underline,
        Placeholder.configure({
          placeholder: 'Write a message...',
        }),
        Link,
        Image.configure({
          HTMLAttributes: {
            class: 'max-w-full',
          },
        }),
        DonationGoalNode,
        HcbCodeNode,
        DonationSummaryNode,
        TopMerchantsNode,
        TopCategoriesNode,
        TopTagsNode,
        TopUsersNode,
      ],
      editorProps: {
        attributes: {
          class: 'outline-none',
          role: 'textbox',
          'aria-multiline': 'true',
          ...(this.labelledByValue && {
            'aria-labelledby': this.labelledByValue,
          }),
        },
      },
      content,
      onUpdate: () => {
        if (this.autosaveValue) {
          debouncedSubmit(true)
        }
      },
    })
  }

  disconnect() {
    this.editor.destroy()
  }

  async submit(autosave) {
    if (autosave !== true && !this.publishedValue) {
      const data = new FormData(this.formTarget)
      const draft = data.get('announcement[draft]')

      if (draft === 'false') {
        const confirmed = await showConfirm(
          `Are you sure you would like to publish this announcement and notify ${this.followersValue} follower${this.followersValue === 1 ? '' : 's'}?`,
          { confirmText: 'Publish' }
        )
        if (!confirmed) return
      }
    }

    this.autosaveInputTarget.value = autosave === true ? 'true' : 'false'
    this.contentInputTarget.value = JSON.stringify(this.editor.getJSON())
    this.formTarget.requestSubmit()
  }

  // Focuses the editor for the next commands, and scrolls to the cursor.
  // tiptap's focus() stopped scrolling in 2.27.2, but 3.x's still does. It
  // focuses on the next frame, and scrolling needs focus, so scroll after that.
  chain() {
    const hadFocus = this.editor.view.hasFocus()
    const chain = this.editor.chain().focus()

    if (!hadFocus) {
      requestAnimationFrame(() => {
        if (!this.editor.isDestroyed) this.editor.commands.scrollIntoView()
      })
    }

    return chain
  }

  focus() {
    this.chain().run()
  }

  bold() {
    this.chain().toggleBold().run()
  }

  italic() {
    this.chain().toggleItalic().run()
  }

  underline() {
    this.chain().toggleUnderline().run()
  }

  h1() {
    this.chain().toggleHeading({ level: 1 }).run()
  }

  h2() {
    this.chain().toggleHeading({ level: 2 }).run()
  }

  h3() {
    this.chain().toggleHeading({ level: 3 }).run()
  }

  strike() {
    this.chain().toggleStrike().run()
  }

  link() {
    // eslint-disable-next-line no-alert
    const url = window.prompt('Link URL')

    if (url === null) {
      return
    }

    if (url === '') {
      this.chain().extendMarkRange('link').unsetLink().run()
    } else {
      this.chain().extendMarkRange('link').setLink({ href: url }).run()
    }
  }

  code() {
    this.chain().toggleCode().run()
  }

  codeBlock() {
    this.chain().toggleCodeBlock().run()
  }

  bulletList() {
    this.chain().toggleBulletList().run()
  }

  orderedList() {
    this.chain().toggleOrderedList().run()
  }

  blockQuote() {
    this.chain().toggleBlockquote().run()
  }

  image() {
    // eslint-disable-next-line no-alert
    const url = window.prompt('Image URL')

    if (url === null || url === '') {
      return
    }

    this.chain().setImage({ src: url }).run()
  }

  async block(type, parameters, blockId) {
    let result
    if (blockId) {
      result = await this.editBlock(blockId, parameters)
    } else {
      result = await this.createBlock(type, parameters)
    }

    if (result !== null && 'errors' in result) {
      return result['errors']
    } else if (!blockId) {
      this.chain().insertContent({ type, attrs: result }).run()
    }

    return null
  }

  async donationGoal() {
    const attrs = await this.createBlock('Announcement::Block::DonationGoal')

    if (attrs !== null) {
      this.chain().addDonationGoal(attrs).run()
    }
  }

  async createBlock(type, parameters) {
    const res = await fetch('/announcements/blocks', {
      method: 'POST',
      body: JSON.stringify({
        type,
        announcement_id: this.announcementIdValue,
        parameters: JSON.stringify(parameters || {}),
      }),
      headers: {
        'Content-Type': 'application/json',
        'X-CSRF-Token': csrf(),
      },
    }).then(r => r.json())

    return res
  }

  async editBlock(id, parameters) {
    const res = await fetch(`/announcements/blocks/${id}`, {
      method: 'PATCH',
      body: JSON.stringify({
        parameters: JSON.stringify(parameters || {}),
      }),
      headers: {
        'Content-Type': 'application/json',
        'X-CSRF-Token': csrf(),
      },
    }).then(res => {
      if (res.status === 400) {
        return res.json()
      } else {
        return res.text().then(html => {
          Turbo.renderStreamMessage(html)
          mountReactNode(null, `block_${id}`)
          return null
        })
      }
    })

    return res
  }
}
