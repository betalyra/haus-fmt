---
"@haus-fmt/haus": minor
---

`inferSchema` knows the official packages: where every value is a `Money`, a `LatLng`, a `Url` and so on, its rule included, the schema imports that type (`import @haus-fmt/money (Money)`) instead of describing its shape. Data with an empty array, or a `Maybe` only seen as `None`, gets a schema too, with `Any` and a comment at the place to fill in: only a real conflict (several kinds at one place, a tag in several forms) is a `HausInferenceError`. `inferenceProblems` still lists those places.
