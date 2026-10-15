import { Controller } from "@hotwired/stimulus"

// Gives feedback while a search is running: the button says "Searching…" and cannot be
// pressed twice. A search can take a few seconds (or longer if Render was asleep).
export default class extends Controller {
  start() {
    const button = this.element.querySelector("button[type=submit]")
    this.label = button.textContent
    button.disabled = true
    button.textContent = "Searching…"
  }

  // Coming back with the browser's back button restores the page with the button still disabled.
  reset() {
    const button = this.element.querySelector("button[type=submit]")
    button.disabled = false
    if (this.label) button.textContent = this.label
  }
}
