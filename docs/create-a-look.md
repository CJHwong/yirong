# Create a Look

Create a Look restyles a photo of you with Gemini or ChatGPT and adds the
result to your face gallery. Yirong calls no AI service: it prepares your
photo and a written prompt, you paste them into a chat, and you paste the
generated image back.

Open it with **File > Create a Look…** or the sparkle tile in the gallery.
The window has four stages: Photo, Style, Send, Import. The window subtitle
shows where you are.

## Photo

The camera starts when the window opens and stops when it closes. The main
camera and live processing pause meanwhile, so the guide never competes with
the swap pipeline for the camera.

- The round shutter takes the photo after a three-second countdown.
- The small picture in the corner is the previous photo. Click it to review
  it full size.
- The photo icon picks an existing picture; the download icon jumps straight
  to importing a result you already have.
- **Use Photo** continues to the next stage.

## Style

Sixteen looks in four groups: Everyday, Glamour, Creative, and Fun. Each
card shows the palette and what it does. Pick a look, pick the intensity
(Subtle, Balanced, Bold), and continue. Makeup looks change the makeup
color and coverage only. Fun looks redraw you as an original stylized
character; the intensity changes the degree of stylization.

## Send

The card walks you through three numbered steps. Each step unlocks the next.

1. **Copy Photo** puts your photo on the clipboard.
2. **Open Chat** opens ChatGPT or Gemini. Paste the photo into a new chat.
3. **Copy Prompt** puts the prompt on the clipboard. It stays locked until
   the photo is copied and a chat is open, because copying the prompt
   replaces the photo on the clipboard. Paste the prompt into the same chat
   and send the message.

The prompt follows the look. A makeup prompt asks for makeup only: it
preserves facial structure, age, skin tone, and identifying details, and
keeps hair, clothing, and background unchanged. A fun prompt redraws the
person as an original stylized character, preserves identity, pose,
accessories, lighting, and gaze, and forbids imitating a copyrighted
character. Both prompts ask for exactly one edited image without text or
a collage. Prompts follow the interface language, including Traditional
Chinese.

## Import

If the clipboard already holds the generated image, Yirong imports it the
moment you arrive. Otherwise paste it yourself, or drop a file on the window.
The guide accepts the image only when it finds exactly one clear face.
Name the look and choose **Add to Gallery**; the window closes and the new
face is selected in the main window.

## Notes

- Your photo leaves your Mac only when you paste it into the chat. Yirong
  never sends anything.
- Closing the window returns you to the Photo stage next time and keeps your
  photo and chosen style. The copy steps start over, because the clipboard
  and the chat session did not survive the close.
- Live face swaps may not preserve every detail. The generated portrait
  enters the gallery exactly as generated.