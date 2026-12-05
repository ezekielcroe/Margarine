# Tables, code and maths

Technical documents are full of things that don’t fit neatly on a phone screen. Margarine gives each of them room.

## Tables

Tap any table to open it full screen, where you can scroll in both directions and pinch to zoom. The header row stays in place while you scroll.

| Fold state | Screen | Best for | Layout | Controls |
| --- | --- | --- | --- | --- |
| Folded | Cover screen | Quick, one-handed reading | Single column | Sheets from the bottom |
| Half-folded | Inner screen, propped | Hands-free reading | Text kept clear of the crease | Lower half |
| Unfolded | Inner screen | Long sessions, wide tables | Two pages, or text plus a side panel | Side panel |
| Slab iPhone | Single screen | Everyday reading | Single column | Sheets from the bottom |

In page mode, a table too big for one page appears as a card. Tap the card to see the whole table.

| # | Element | Symbol | Atomic mass |
| --- | --- | --- | --- |
| 1 | Hydrogen | H | 1.008 |
| 2 | Helium | He | 4.0026 |
| 3 | Lithium | Li | 6.94 |
| 4 | Beryllium | Be | 9.0122 |
| 5 | Boron | B | 10.81 |
| 6 | Carbon | C | 12.011 |
| 7 | Nitrogen | N | 14.007 |
| 8 | Oxygen | O | 15.999 |
| 9 | Fluorine | F | 18.998 |
| 10 | Neon | Ne | 20.180 |
| 11 | Sodium | Na | 22.990 |
| 12 | Magnesium | Mg | 24.305 |
| 13 | Aluminium | Al | 26.982 |
| 14 | Silicon | Si | 28.085 |
| 15 | Phosphorus | P | 30.974 |
| 16 | Sulfur | S | 32.06 |
| 17 | Chlorine | Cl | 35.45 |
| 18 | Argon | Ar | 39.948 |

## Code

Code blocks are coloured by language. Use the **Copy** button in the corner to copy one.

```swift
struct Reader {
    var position: Position

    mutating func restore(after change: LayoutChange) {
        // Anchor to the paragraph, not to a pixel offset.
        position = position.reanchored(for: change)
    }
}
```

```python
def reading_time(words: int, wpm: int = 230) -> int:
    """Minutes to read, rounded up."""
    return -(-words // wpm)
```

## Maths

Inline maths sits within a sentence, like $e^{i\pi} + 1 = 0$, and display maths gets its own line:

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

## Task lists and footnotes

- [x] Open a folder
- [x] Read a file
- [ ] Highlight something you like

Footnotes work too.[^1]

[^1]: Tap a footnote’s number to read it over the page. “Go to note” jumps down here, and the arrow or Back takes you back.
