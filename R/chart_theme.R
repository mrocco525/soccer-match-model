# Shared ggplot look for every chart in docs/.
# Colours follow one fixed order so a source keeps its colour on every chart:
# goals model = blue, raw xG model = light orange, recalibrated xG model =
# dark orange (same hue: it is the same model, sharpened), market = aqua.

library(ggplot2)

source_colours <- c(
  "Goals model" = "#257de0",
  "xG model" = "#f5a06e",
  "xG model (recalibrated)" = "#c4501a",
  "Market (closing)" = "#00b894"
)

ink_primary <- "#191919"
ink_secondary <- "#666666"
grid_colour <- "#e6e6e6"

theme_model <- function(base_size = 11) {
  theme_minimal(base_size = base_size) +
    theme(
      plot.title = element_text(colour = ink_primary, face = "bold"),
      plot.subtitle = element_text(colour = ink_secondary),
      plot.caption = element_text(colour = ink_secondary, hjust = 0),
      axis.text = element_text(colour = ink_secondary),
      axis.title = element_text(colour = ink_secondary),
      legend.text = element_text(colour = ink_secondary),
      legend.title = element_blank(),
      legend.position = "top",
      legend.justification = "left",
      panel.grid.major = element_line(colour = grid_colour, linewidth = 0.3),
      panel.grid.minor = element_blank(),
      strip.text = element_text(colour = ink_primary, face = "bold", hjust = 0),
      plot.background = element_rect(fill = "white", colour = NA)
    )
}

save_chart <- function(plot, file, width = 8, height = 5) {
  ggsave(file, plot, width = width, height = height, dpi = 150, bg = "white")
  message("Saved ", file)
}
