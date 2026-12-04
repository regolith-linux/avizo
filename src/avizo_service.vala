using Gtk;
using GtkLayerShell;

[CCode (cname = "gdk_wayland_display_get_type")]
extern Type get_wayland_type();

[GtkTemplate (ui = "/org/danb/avizo/ui/avizo.ui")]
public class AvizoWindow : Gtk.Window
{
	private string _image_path = "";
	public string image_path
	{
		set
		{
			if (value != "")
			{
				_image_path = value;
				_image_resource = "";
				queue_update_image();
			}
		}
	}

	private string _image_resource = "";
	public string image_resource
	{
		set
		{
			if (value != "")
			{
				_image_resource = value;
				_image_path = "";
				queue_update_image();
			}
		}
	}

	public double image_opacity
	{
		get
		{
			return image.opacity;
		}
		set
		{
			image.opacity = value;
		}
	}

	public double progress { get; set; }

	public int monitor { get; set; }

	public bool disable_progress { get; set; }

	// An optional line of text (such as the name of the device), drawn under
	// the image, above the progress indicator or in its place.
	public string text { get; set; default = ""; }

	public string font { get; set; default = "Sans Bold"; }

	public int font_size { get; set; }

	private int _width = 248;
	public int width
	{
		get
		{
			return _width;
		}

		set
		{
			_width = value;

			set_size_request(_width, _height);
		}
	}

	private int _height = 232;
	public int height
	{
		get
		{
			return _height;
		}

		set
		{
			_height = value;

			set_size_request(_width, _height);
		}
	}

	public int padding { get; set; }
	public double x_offset { get; set; }
	public double y_offset { get; set; }
	public int border_radius { get; set; }
	public new int border_width { get; set; }

	public int block_height { get; set; }
	public int block_spacing { get; set; }
	public int block_count { get; set; }

	public double fade_in { get; set; }
	public double fade_out { get; set; }

	public Gdk.RGBA background { get; set; default = Gdk.RGBA(); }
	public Gdk.RGBA border_color { get; set; default = Gdk.RGBA(); }
	public Gdk.RGBA bar_fg_color { get; set; default = Gdk.RGBA(); }
	public Gdk.RGBA bar_bg_color { get; set; default = Gdk.RGBA(); }
	public Gdk.RGBA text_color { get; set; default = Gdk.RGBA(); }

	// Whether the pictures are painted as shapes in text_color: the built-in
	// images and those of the icon theme (instead of the colour of the bar).
	public bool pictures_in_text_color { get; set; }

	// Whether the notification is for a muted device: the filled part of the
	// bar (and a theme picture) then uses bar_fg_muted_color, if that is set.
	public bool muted { get; set; }
	public Gdk.RGBA bar_fg_muted_color { get; set; default = Gdk.RGBA(); }
	public bool bar_fg_muted_color_set { get; set; }

	// Above a progress of 1, the whole bar stands for overamplified_max (at
	// least 1), and the filled part past the full mark is drawn in
	// bar_fg_overamplified_color.
	public double overamplified_max { get; set; default = 1.5; }
	public Gdk.RGBA bar_fg_overamplified_color { get; set; default = Gdk.RGBA(); }

	// Show the pictures of the icon theme (icon_theme, or the desktop's if it
	// is empty) in place of the built-in images that have one.
	public bool use_icon_theme { get; set; }
	public string icon_theme { get; set; default = ""; }

	private new double opacity = 0;
	private bool is_fade_in = true;
	private int64 prev_frame_time = 0;
	private uint prev_callback_id = 0;
	private bool on_focused_output = false;
	private uint place_timeout_id = 0;
	private uint update_image_id = 0;

	[GtkChild]
	private unowned Gtk.Image image;

	public AvizoWindow()
	{
		var screen = get_screen();
		var visual = screen.get_rgba_visual();
		if (visual != null && screen.is_composited())
		{
			set_visual(visual);
		}

		draw.connect(on_draw);
		notify["scale-factor"].connect(update_image);
		notify.connect((object, pspec) =>
		{
			switch (pspec.name)
			{
				case "text":
				case "font":
				case "font-size":
				case "disable-progress":
				case "height":
				case "padding":
				case "border-width":
				case "block-height":
					update_image_space();
					break;
				// A theme picture depends on the progress (above 1 or not)
				// and takes the colour of the bar.
				case "progress":
				case "muted":
				case "bar-fg-color":
				case "bar-fg-muted-color":
				case "bar-fg-muted-color-set":
				case "icon-theme":
					if (use_icon_theme && _image_resource != "")
					{
						queue_update_image();
					}
					break;
				// Built-in images and theme pictures may be painted in the
				// colour of the text.
				case "text-color":
				case "pictures-in-text-color":
				case "use-icon-theme":
					if (_image_resource != "")
					{
						queue_update_image();
					}
					break;
			}
		});
	}

	// The text, laid out on one line that fits the notification's inner width,
	// ellipsized at the end if it is too long; null if there is no text.
	private Pango.Layout? create_text_layout()
	{
		if (text == null || text == "")
		{
			return null;
		}

		var layout = create_pango_layout(text);
		var font_description = Pango.FontDescription.from_string(font);
		if (font_size > 0)
		{
			font_description.set_absolute_size(font_size * Pango.SCALE);
		}
		layout.set_font_description(font_description);
		layout.set_single_paragraph_mode(true);
		layout.set_width(int.max(_width - 2 * padding - 2 * border_width, 1) * Pango.SCALE);
		layout.set_ellipsize(Pango.EllipsizeMode.END);
		layout.set_alignment(Pango.Alignment.CENTER);
		return layout;
	}

	// The top of the text: right above the progress indicator, or where the
	// progress indicator would be if it is disabled.
	private double text_top(Pango.Layout layout)
	{
		int text_height;
		layout.get_pixel_size(null, out text_height);

		double bottom = _height - padding - border_width;
		if (!disable_progress)
		{
			bottom -= block_height + padding / 2.0;
		}
		return bottom - text_height;
	}

	// Centers the image in the space above the text, or in the whole
	// notification (as without text) if there is none.
	private void update_image_space()
	{
		var layout = create_text_layout();
		var margin = layout == null ? 0 : int.max((int) Math.ceil(_height - text_top(layout)), 0);
		if (image.margin_bottom != margin)
		{
			image.margin_bottom = margin;
		}
	}

	// The colour of the filled part of the bar up to the full mark, which a
	// theme picture takes too.
	private Gdk.RGBA fill_color()
	{
		return muted && bar_fg_muted_color_set ? bar_fg_muted_color : bar_fg_color;
	}

	// The colour of a theme picture: that of the text if the pictures take it,
	// otherwise that of the bar.
	private Gdk.RGBA picture_color()
	{
		return pictures_in_text_color ? text_color : fill_color();
	}

	// Updates the image once the properties that a call sets have all arrived,
	// before the next frame is drawn.
	private void queue_update_image()
	{
		if (update_image_id == 0)
		{
			update_image_id = Idle.add_full(Priority.HIGH_IDLE, () =>
			{
				update_image_id = 0;
				update_image();
				return Source.REMOVE;
			});
		}
	}

	// Renders the image at the output's scale factor, so that it stays sharp on
	// scaled outputs (GTK draws a plain pixbuf at scale 1 and stretches it).
	private void update_image()
	{
		int scale = int.max(get_scale_factor(), 1);
		Gdk.Pixbuf? pixbuf = null;

		try
		{
			if (_image_resource != "")
			{
				var path = @"/org/danb/avizo/data/images/$(_image_resource)";
				var natural = new Gdk.Pixbuf.from_resource(path + ".png");
				if (use_icon_theme)
				{
					var surface = render_theme_icon(_image_resource, scale);
					if (surface != null)
					{
						image.set_from_surface(surface);
						return;
					}
				}
				pixbuf = natural;
				if (scale > 1)
				{
					try
					{
						pixbuf = render_like(path + ".svg", natural, scale);
					}
					catch (Error e)
					{
						pixbuf = natural.scale_simple(natural.width * scale,
							natural.height * scale, Gdk.InterpType.BILINEAR);
					}
				}
				if (pictures_in_text_color)
				{
					image.set_from_surface(paint_shape(pixbuf, 0, 0, pixbuf.width, pixbuf.height, scale));
					return;
				}
			}
			else if (_image_path != "")
			{
				int width, height;
				if (Gdk.Pixbuf.get_file_info(_image_path, out width, out height) == null)
				{
					throw new FileError.INVAL(@"unknown image format: $(_image_path)");
				}
				pixbuf = new Gdk.Pixbuf.from_file_at_scale(_image_path,
					width * scale, height * scale, true);
			}
		}
		catch (Error e)
		{
			warning("Could not load image: %s", e.message);
			return;
		}

		if (pixbuf != null)
		{
			image.set_from_surface(Gdk.cairo_surface_create_from_pixbuf(pixbuf, scale, null));
		}
	}

	// The icon names of the theme pictures for a built-in image, in the order
	// to try them; empty if there are none.
	private string[] theme_icon_names(string resource)
	{
		var name = resource.has_suffix("_dark") ? resource.substring(0, resource.length - 5) : resource;
		switch (name)
		{
			case "volume_muted":
				return { "audio-volume-muted-symbolic" };
			case "volume_low":
				return { "audio-volume-low-symbolic" };
			case "volume_medium":
				return { "audio-volume-medium-symbolic" };
			case "volume_high":
				if (progress > 1)
				{
					return { "audio-volume-overamplified-symbolic", "audio-volume-high-symbolic" };
				}
				return { "audio-volume-high-symbolic" };
			case "mic_muted":
				return { "microphone-sensitivity-muted-symbolic" };
			case "mic_unmuted":
				return { "microphone-sensitivity-high-symbolic" };
			case "brightness_low":
				return { "display-brightness-low-symbolic", "display-brightness-symbolic" };
			case "brightness_medium":
				return { "display-brightness-medium-symbolic", "display-brightness-symbolic" };
			case "brightness_high":
				return { "display-brightness-high-symbolic", "display-brightness-symbolic" };
			default:
				return {};
		}
	}

	// Renders the theme picture for a built-in image at the given scale, in the
	// colour of the bar; null if the theme has none. Theme icons are drawn on
	// one grid, so all of them get one size: that of the built-in full volume
	// image (80x76), where the built-in images are shown.
	private const int THEME_ICON_SIZE = 76;

	private Cairo.Surface? render_theme_icon(string resource, int scale)
	{
		var name = icon_theme;
		if (name == null || name == "")
		{
			name = Gtk.Settings.get_for_screen(get_screen()).gtk_icon_theme_name;
		}
		var theme = create_icon_theme(name);
		var dirs = theme_dirs(theme, name ?? "");
		Gtk.IconTheme? hicolor = null;

		int size = THEME_ICON_SIZE;
		foreach (var icon_name in theme_icon_names(resource))
		{
			var info = theme.lookup_icon_for_scale(icon_name, size, scale, Gtk.IconLookupFlags.FORCE_SIZE);
			if (info != null && !in_dirs(info.get_filename(), dirs))
			{
				// GTK looks in its own default theme (Adwaita) before hicolor,
				// but that one only counts if the theme inherits from it: look
				// in hicolor alone before taking the icon as absent.
				if (hicolor == null)
				{
					hicolor = create_icon_theme("hicolor");
				}
				info = hicolor.lookup_icon_for_scale(icon_name, size, scale, Gtk.IconLookupFlags.FORCE_SIZE);
				if (info != null && !in_dirs(info.get_filename(), dirs))
				{
					info = null;
				}
			}
			if (info == null)
			{
				continue;
			}

			Gdk.Pixbuf icon;
			try
			{
				icon = info.load_icon();
			}
			catch (Error e)
			{
				warning("Could not load icon %s: %s", icon_name, e.message);
				continue;
			}

			// The icon is a shape: paint it in the colour of the bar (or of
			// the text), centred in a square of the one size (whatever the
			// built-in image's size).
			return paint_shape(icon, (size * scale - icon.width) / 2.0,
				(size * scale - icon.height) / 2.0, size * scale, size * scale, scale);
		}
		return null;
	}

	// Paints the shape of a picture (its alpha) in the colour of theme
	// pictures, at (x, y) in a surface of the given size in device pixels.
	private Cairo.Surface paint_shape(Gdk.Pixbuf shape, double x, double y, int width, int height, int scale)
	{
		var surface = new Cairo.ImageSurface(Cairo.Format.ARGB32, width, height);
		var ctx = new Cairo.Context(surface);
		var mask = Gdk.cairo_surface_create_from_pixbuf(shape, 1, null);
		Gdk.cairo_set_source_rgba(ctx, picture_color());
		ctx.mask_surface(mask, x, y);
		surface.set_device_scale(scale, scale);
		return surface;
	}

	// A fresh theme each time: it follows a change of the desktop theme and
	// sees themes installed since the last notification. Without a name, it is
	// the desktop's theme.
	private Gtk.IconTheme create_icon_theme(string? name)
	{
		var theme = new Gtk.IconTheme();
		theme.set_screen(get_screen());
		if (name != null && name != "")
		{
			theme.set_custom_theme(name);
		}
		return theme;
	}

	// The directories of the theme, of the themes it inherits from, and of
	// hicolor (which every theme falls back to). GTK also falls back to its
	// own default theme (Adwaita) and built-in images, which are not the
	// theme's. As in GTK, the index.theme of a theme is the first one in the
	// search path, and its icons may be in any of the search path's folders.
	private static string[] theme_dirs(Gtk.IconTheme theme, string name)
	{
		string[] search_path;
		theme.get_search_path(out search_path);

		string[] names = { name, "hicolor" };
		string[] dirs = {};
		for (int i = 0; i < names.length; i++)
		{
			if (names[i] == "")
			{
				continue;
			}

			KeyFile? index = null;
			foreach (var base_dir in search_path)
			{
				var file = new KeyFile();
				try
				{
					file.load_from_file(Path.build_filename(base_dir, names[i], "index.theme"), KeyFileFlags.NONE);
				}
				catch (Error e)
				{
					continue;
				}
				index = file;
				break;
			}
			if (index == null)
			{
				continue;
			}

			foreach (var base_dir in search_path)
			{
				dirs += Path.build_filename(base_dir, names[i]) + "/";
			}
			try
			{
				foreach (var parent in index.get_string_list("Icon Theme", "Inherits"))
				{
					if (!(parent in names))
					{
						names += parent;
					}
				}
			}
			catch (Error e)
			{
			}
		}
		return dirs;
	}

	private static bool in_dirs(string? filename, string[] dirs)
	{
		if (filename != null)
		{
			foreach (var dir in dirs)
			{
				if (filename.has_prefix(dir))
				{
					return true;
				}
			}
		}
		return false;
	}

	// Renders the SVG source of a built-in image so that it lines up with the
	// PNG at scale times its size: the PNGs are renders of the SVGs cropped to
	// different margins, so match the drawn (non-transparent) part of both.
	private static Gdk.Pixbuf render_like(string svg_path, Gdk.Pixbuf png, int scale) throws Error
	{
		var png_box = content_box(png);
		var svg_natural = new Gdk.Pixbuf.from_resource(svg_path);
		var svg_natural_box = content_box(svg_natural);
		double factor = (double) (png_box.width * scale) / svg_natural_box.width;

		var svg = new Gdk.Pixbuf.from_resource_at_scale(svg_path,
			(int) Math.round(svg_natural.width * factor),
			(int) Math.round(svg_natural.height * factor), true);
		var svg_box = content_box(svg);

		var result = new Gdk.Pixbuf(Gdk.Colorspace.RGB, true, 8,
			png.width * scale, png.height * scale);
		result.fill(0);
		int x = png_box.x * scale;
		int y = png_box.y * scale;
		int width = int.min(svg_box.width, result.width - x);
		int height = int.min(svg_box.height, result.height - y);
		svg.copy_area(svg_box.x, svg_box.y, width, height, result, x, y);
		return result;
	}

	// The smallest rectangle holding every pixel that is not fully transparent.
	private static Gdk.Rectangle content_box(Gdk.Pixbuf pixbuf)
	{
		var box = Gdk.Rectangle() { x = 0, y = 0, width = pixbuf.width, height = pixbuf.height };
		if (!pixbuf.has_alpha || pixbuf.n_channels != 4)
		{
			return box;
		}

		unowned uint8[] pixels = pixbuf.get_pixels_with_length();
		int stride = pixbuf.rowstride;
		int left = pixbuf.width, right = -1, top = pixbuf.height, bottom = -1;
		for (int y = 0; y < pixbuf.height; y++)
		{
			for (int x = 0; x < pixbuf.width; x++)
			{
				if (pixels[y * stride + x * 4 + 3] != 0)
				{
					left = int.min(left, x);
					right = int.max(right, x);
					top = int.min(top, y);
					bottom = int.max(bottom, y);
				}
			}
		}
		if (right >= 0)
		{
			box = Gdk.Rectangle() { x = left, y = top, width = right - left + 1, height = bottom - top + 1 };
		}
		return box;
	}

	// Shows the window on the given output (Wayland only).
	public void show_on_monitor(Gdk.Monitor monitor)
	{
		on_focused_output = false;
		GtkLayerShell.set_monitor(this, monitor);
		place_on(monitor);
		show_animated();
	}

	// Shows the window on the output the compositor picks for a surface that
	// names none, i.e. the focused output (Wayland only).
	public void show_on_focused_output()
	{
		// A shown surface stays on its output: show it afresh, so that it
		// follows a focus change since the last time.
		if (get_mapped())
		{
			hide();
		}
		on_focused_output = true;
		// No output: the compositor picks the focused one.
		Gdk.Monitor? no_monitor = null;
		GtkLayerShell.set_monitor(this, no_monitor);
		show_animated();

		// The output is only known once the surface is on it, so the offsets
		// can only be applied then.
		if (place_timeout_id == 0)
		{
			place_timeout_id = Timeout.add(20, () =>
			{
				var window = get_window();
				if (!on_focused_output || !get_visible() || window == null)
				{
					place_timeout_id = 0;
					return Source.REMOVE;
				}
				var monitor = get_display().get_monitor_at_window(window);
				if (monitor != null)
				{
					place_on(monitor);
				}
				return Source.CONTINUE;
			});
		}
	}

	private void place_on(Gdk.Monitor monitor)
	{
		var margin_top = (int) Math.lround((monitor.workarea.height - _height) * y_offset);
		var margin_left = (int) Math.lround((monitor.workarea.width - _width) * x_offset);
		if (GtkLayerShell.get_margin(this, GtkLayerShell.Edge.TOP) != margin_top)
		{
			GtkLayerShell.set_margin(this, GtkLayerShell.Edge.TOP, margin_top);
		}
		if (GtkLayerShell.get_margin(this, GtkLayerShell.Edge.LEFT) != margin_left)
		{
			GtkLayerShell.set_margin(this, GtkLayerShell.Edge.LEFT, margin_left);
		}
	}

	public void show_animated()
	{
		remove_tick_callback(prev_callback_id);
		is_fade_in = true;
		prev_callback_id = add_tick_callback(animation_tick);
		show();
	}

	public void hide_animated()
	{
		remove_tick_callback(prev_callback_id);
		is_fade_in = false;
		prev_callback_id = add_tick_callback(animation_tick);
	}

	private bool animation_tick(Gtk.Widget widget, Gdk.FrameClock frame_clock)
	{
		frame_clock.begin_updating();
		int64 animation_us_elapsed;
		if (prev_frame_time == 0)
		{
			animation_us_elapsed = 0;
		}
		else
		{
			animation_us_elapsed = (frame_clock.get_frame_time() - prev_frame_time);
		}

		prev_frame_time = frame_clock.get_frame_time();
		var animation_sec_elapsed = (double)animation_us_elapsed / 1000000;
		//var animation_sec_elapsed = (double)us_elapsed(frame_clock) / 1000000;
		//print("ms elapsed: %lld, sec elapsed: %f, fade in : %f, fade out: %f\n", animation_us_elapsed / 1000, animation_sec_elapsed, fade_in, fade_out);
		if (is_fade_in)
		{
			if (opacity >= 1)
			{
				prev_frame_time = 0;
				frame_clock.end_updating();
				return false;
			}

			opacity += animation_sec_elapsed / fade_in;
			if (opacity > 1)
			{
				opacity = 1;
			}

			widget.set_opacity(opacity);
		}
		else
		{
			if (opacity <= 0)
			{
				hide();
				prev_frame_time = 0;
				frame_clock.end_updating();
				return false;
			}

			opacity -= animation_sec_elapsed / fade_out;
			if (opacity < 0)
			{
				opacity = 0;
			}

			widget.set_opacity(opacity);
		}

		frame_clock.end_updating();
		return true; // Keep going
	}

	private bool on_draw(Gtk.Widget widget, Cairo.Context ctx)
	{
		double block_width = (_width - 2 * padding - 2 * border_width -
		                      (double) ((block_count - 1) * block_spacing)) / block_count;

		double blocks_x = padding + border_width;
		double blocks_y = _height - padding - border_width - block_height;

		ctx.set_operator(Cairo.Operator.SOURCE);
		ctx.paint();

		ctx.set_operator(Cairo.Operator.CLEAR);
		draw_rect(ctx, 0, 0, _width, _height);

		ctx.set_operator(Cairo.Operator.SOURCE);
		Gdk.cairo_set_source_rgba(ctx, border_color);
		draw_round_rect(ctx, 0, 0, _width, _height, border_radius);

		Gdk.cairo_set_source_rgba(ctx, background);
		draw_round_rect(ctx, border_width, border_width, _width - 2 * border_width, _height - 2 * border_width, int.max(border_radius - border_width, 0));

		if (disable_progress)
		{
			Gdk.cairo_set_source_rgba(ctx, background);
		}
		else
		{
			Gdk.cairo_set_source_rgba(ctx, bar_bg_color);
		}

		for (int i = 0; i < block_count; i++)
		{
			draw_rect(ctx, blocks_x + (block_width + block_spacing) * i,
			               blocks_y,
			               block_width,
			               block_height);
		}

		if (!disable_progress && progress > 1)
		{
			draw_overamplified_progress(ctx, block_width, blocks_x, blocks_y);
		}
		else if (!disable_progress)
		{
			Gdk.cairo_set_source_rgba(ctx, fill_color());

			if (block_spacing > 0)
			{
				for (int i = 0; i < (int) (block_count * progress); i++)
				{
					draw_rect(ctx, blocks_x + (block_width + block_spacing) * i,
					               blocks_y,
					               block_width,
					               block_height);
				}
			}
			else
			{
				var width = block_width * block_count * double.max(progress, 0);
				var height = block_height;
				draw_rect(ctx, blocks_x,
				               blocks_y,
				               width,
				               height);
			}
		}

		ctx.set_operator(Cairo.Operator.OVER);

		var layout = create_text_layout();
		if (layout != null)
		{
			// Blend the glyph edges with the background (OVER, not SOURCE).
			ctx.move_to(padding + border_width, text_top(layout));
			Gdk.cairo_set_source_rgba(ctx, text_color);
			Pango.cairo_show_layout(ctx, layout);
		}

		return false;
	}

	// Draws a progress above 1: the whole bar stands for overamplified_max
	// (at least 1), and the filled part past the full mark (1 / maximum of
	// the bar) is in the overamplified colour.
	private void draw_overamplified_progress(Cairo.Context ctx, double block_width,
	                                         double blocks_x, double blocks_y)
	{
		double maximum = double.max(overamplified_max, 1);
		double value = double.min(progress, maximum);

		if (block_spacing > 0)
		{
			int filled = (int) (block_count * value / maximum);
			for (int i = 0; i < filled; i++)
			{
				var x = blocks_x + (block_width + block_spacing) * i;
				if ((i + 1) * maximum > block_count)
				{
					draw_overamplified_rect(ctx, x, blocks_y, block_width, block_height);
				}
				else
				{
					Gdk.cairo_set_source_rgba(ctx, fill_color());
					draw_rect(ctx, x, blocks_y, block_width, block_height);
				}
			}
		}
		else
		{
			var total = block_width * block_count;
			var filled = total * value / maximum;
			var mark = total / maximum;

			// Whole pixels: the overamplified colour does not bleed into the
			// unfilled part, nor the background into the full mark.
			ctx.save();
			ctx.set_antialias(Cairo.Antialias.NONE);
			Gdk.cairo_set_source_rgba(ctx, fill_color());
			draw_rect(ctx, blocks_x, blocks_y, double.min(filled, mark), block_height);
			if (filled > mark)
			{
				draw_overamplified_rect(ctx, blocks_x + mark, blocks_y, filled - mark, block_height);
			}
			ctx.restore();
		}
	}

	// Paints a part of the bar past the full mark. The overamplified colour is
	// laid over the background colour of the notification, so a translucent
	// colour mixes with that background rather than leaving the bar
	// see-through there.
	private void draw_overamplified_rect(Cairo.Context ctx, double x, double y, double w, double h)
	{
		Gdk.cairo_set_source_rgba(ctx, background);
		draw_rect(ctx, x, y, w, h);
		ctx.set_operator(Cairo.Operator.OVER);
		Gdk.cairo_set_source_rgba(ctx, bar_fg_overamplified_color);
		draw_rect(ctx, x, y, w, h);
		ctx.set_operator(Cairo.Operator.SOURCE);
	}

	private void draw_rect(Cairo.Context ctx, double x, double y, double w, double h)
	{
		ctx.line_to(x, y);
		ctx.line_to(x + w, y);
		ctx.line_to(x + w, y + h);
		ctx.line_to(x, y + h);
		ctx.close_path();
		ctx.fill();
	}

	private void draw_round_rect(Cairo.Context ctx, double x, double y, double w, double h, double r)
	{
		ctx.move_to(x + r, y);
		ctx.line_to(x + w - r, y);

		ctx.arc(x + w - r, y + r, r, -Math.PI / 2, 0);

		ctx.line_to(x + w, y + h - r);

		ctx.arc(x + w - r, y + h - r, r, 0, Math.PI / 2);

		ctx.line_to(x + r, y + h);

		ctx.arc(x + r, y + h - r, r, Math.PI / 2, Math.PI);

		ctx.line_to(x, y + r);

		ctx.arc(x + r, y + r, r, Math.PI, 3 * Math.PI / 2);

		ctx.close_path();
		ctx.fill();
	}
}


// The colours that the GTK theme in use gives an OSD, as the X11 session's
// OSD takes them: those of a top-level window with the osd style class and,
// inside it, of the blocks of a horizontal continuous level bar.
public class OsdThemeColors
{
	public Gdk.RGBA background;
	public Gdk.RGBA border;
	public Gdk.RGBA text;
	public Gdk.RGBA filled;
	public Gdk.RGBA empty;

	// The theme's colours; null if the theme is to be ignored, that is if the
	// background of its osd window is fully transparent.
	public static OsdThemeColors? from_theme()
	{
		var window = new Gtk.Window();
		var context = window.get_style_context();
		context.add_class("osd");

		var colors = new OsdThemeColors();
		colors.background = color_property(context, "background-color");
		colors.border = color_property(context, "border-top-color");
		colors.text = context.get_color(Gtk.StateFlags.NORMAL);
		window.destroy();
		if (colors.background.alpha <= 0)
		{
			return null;
		}

		colors.filled = color_property(block_context("filled"), "background-color");
		if (colors.filled.alpha <= 0)
		{
			colors.filled = colors.text;
		}

		colors.empty = color_property(block_context("empty"), "background-color");
		if (colors.empty.alpha <= 0)
		{
			// As the client derives it from a background that is set.
			colors.empty = colors.background;
			colors.empty.red /= 1.5;
			colors.empty.green /= 1.5;
			colors.empty.blue /= 1.5;
		}
		return colors;
	}

	// The style of a block of a horizontal continuous level bar with no
	// offsets in an osd window: window.osd levelbar trough block.<style_class>.
	private static Gtk.StyleContext block_context(string style_class)
	{
		var path = new Gtk.WidgetPath();
		var pos = path.append_type(typeof(Gtk.Window));
		path.iter_set_object_name(pos, "window");
		path.iter_add_class(pos, "osd");
		pos = path.append_type(typeof(Gtk.LevelBar));
		path.iter_set_object_name(pos, "levelbar");
		path.iter_add_class(pos, "horizontal");
		path.iter_add_class(pos, "continuous");
		pos = path.append_type(Type.NONE);
		path.iter_set_object_name(pos, "trough");
		pos = path.append_type(Type.NONE);
		path.iter_set_object_name(pos, "block");
		path.iter_add_class(pos, style_class);

		var context = new Gtk.StyleContext();
		context.set_path(path);
		return context;
	}

	private static Gdk.RGBA color_property(Gtk.StyleContext context, string property)
	{
		var value = context.get_property(property, Gtk.StateFlags.NORMAL);
		var color = (Gdk.RGBA*) value.get_boxed();
		return color != null ? *color : Gdk.RGBA();
	}
}

[DBus (name = "org.danb.avizo.service")]
public class AvizoService : GLib.Object
{
	// The colours of the windows (background, border_color, bar_fg_color,
	// bar_bg_color and text_color) are not among these: each one is the
	// colour set for the notification, or else the theme's, or else the
	// built-in one (see update_colors).
	private static string[] props = {
		"image_opacity", "progress", "disable_progress", "width", "height", "padding", "monitor",
		"border_radius", "border_width", "block_height", "block_spacing", "block_count", "fade_in", "fade_out",
		"x_offset", "y_offset", "text", "font", "font_size",
		"muted", "bar_fg_muted_color", "bar_fg_muted_color_set", "overamplified_max",
		"bar_fg_overamplified_color", "use_icon_theme", "icon_theme",
	};

	// Each notification shows the image that was set last: image_path or
	// image_resource. Setting either one passes it on to the windows every
	// time, also when the value is unchanged; a property binding would skip
	// that, and would apply both to a new window in a fixed order.
	private string _image_path = "";
	private string _image_resource = "volume_muted";
	private bool _image_from_path = false;

	public string image_path
	{
		get
		{
			return _image_path;
		}

		set
		{
			_image_path = value;
			_image_from_path = value != "";
			update_window_images();
		}
	}

	public string image_resource
	{
		get
		{
			return _image_resource;
		}

		set
		{
			_image_resource = value;
			if (value != "")
			{
				_image_from_path = false;
			}
			update_window_images();
		}
	}

	public double image_opacity { get; set; default = 1.0; }
	public double progress { get; set; default = 0.0; }
	public int width { get; set; default = 248; }
	public int height { get; set; default = 232; }
	public int padding { get; set; default = 24; }
	public double y_offset { get; set; default = 0.75; }
	public double x_offset { get; set; default = 0.50; }
	public int border_radius { get; set; default = 16; }
	public int border_width { get; set; default = 1; }
	public int block_height { get; set; default = 10; }
	public int block_spacing { get; set; default = 2; }
	public int block_count { get; set; default = 20; }
	public double fade_in { get; set; default = 0.2; }
	public double fade_out { get; set; default = 0.5; }
	// The colours set for the notification (on the command line or in the
	// configuration file), each one used only if its *_set is true; the
	// client sends all the *_set flags with every notification. Without a
	// text colour, a bar_fg_color that is set colours the text too.
	public Gdk.RGBA background { get; set; default = DEFAULT_BACKGROUND; }
	public bool background_set { get; set; default = false; }
	public Gdk.RGBA border_color { get; set; default = DEFAULT_BORDER_COLOR; }
	public bool border_color_set { get; set; default = false; }
	public Gdk.RGBA bar_fg_color { get; set; default = DEFAULT_BAR_FG_COLOR; }
	public bool bar_fg_color_set { get; set; default = false; }
	public Gdk.RGBA bar_bg_color { get; set; default = DEFAULT_BAR_BG_COLOR; }
	public bool bar_bg_color_set { get; set; default = false; }
	public Gdk.RGBA text_color { get; set; default = DEFAULT_BAR_FG_COLOR; }
	public bool text_color_set { get; set; default = false; }
	public int monitor { get; set; default = -1; }
	public bool focused_output { get; set; default = false; }
	public bool disable_progress { get; set; default = false; }
	public string text { get; set; default = ""; }
	public string font { get; set; default = "Sans Bold"; }
	public int font_size { get; set; default = 16; }
	public bool muted { get; set; default = false; }
	public Gdk.RGBA bar_fg_muted_color { get; set; default = rgba(0, 0, 0, 0.8); }
	public bool bar_fg_muted_color_set { get; set; default = false; }
	public double overamplified_max { get; set; default = 1.5; }
	public Gdk.RGBA bar_fg_overamplified_color { get; set; default = rgba(224, 27, 36, 0.8); }
	public bool use_icon_theme { get; set; default = false; }
	public string icon_theme { get; set; default = ""; }

	private Array<AvizoWindow> _windows = new Array<AvizoWindow>();
	// Counts the Show() calls: only the hide timer of the latest one hides the
	// notification, so each call decides how long the notification stays.
	private uint _show_serial = 0;

	// The longest time a notification stays, in seconds: longer times would
	// overflow the timer's milliseconds.
	private const double MAX_SECONDS = 3600;

	// The built-in colours, for those that are neither set nor in the theme.
	private const Gdk.RGBA DEFAULT_BACKGROUND = { 160 / 255.0, 160 / 255.0, 160 / 255.0, 0.8 };
	private const Gdk.RGBA DEFAULT_BORDER_COLOR = { 90 / 255.0, 90 / 255.0, 90 / 255.0, 0.8 };
	private const Gdk.RGBA DEFAULT_BAR_FG_COLOR = { 0, 0, 0, 0.8 };
	private const Gdk.RGBA DEFAULT_BAR_BG_COLOR = { 106 / 255.0, 106 / 255.0, 106 / 255.0, 0.8 };

	// The colours of the GTK theme in use, or null if it is to be ignored.
	private OsdThemeColors? _theme_colors = null;

	// Watches the user's GTK settings file, which GTK reads only at startup.
	private FileMonitor? _gtk_settings_monitor = null;

	public AvizoService()
	{
		_theme_colors = OsdThemeColors.from_theme();

		// The theme name changes when the desktop's theme does (through
		// GSettings on Wayland, XSETTINGS on X11), the dark variant when the
		// stored preference does: restyle what is shown. A new icon theme
		// replaces the theme pictures.
		var settings = Gtk.Settings.get_default();
		if (settings != null)
		{
			settings.notify["gtk-theme-name"].connect(on_theme_changed);
			settings.notify["gtk-application-prefer-dark-theme"].connect(on_theme_changed);
			settings.notify["gtk-icon-theme-name"].connect(update_window_images);
			watch_dark_preference();
		}
	}

	// GTK takes the user's dark-variant preference from their settings.ini
	// once, at startup: follow later changes of it too, as of the theme name.
	private void watch_dark_preference()
	{
		var file = File.new_for_path(Path.build_filename(Environment.get_user_config_dir(),
			"gtk-3.0", "settings.ini"));
		try
		{
			_gtk_settings_monitor = file.monitor_file(FileMonitorFlags.NONE);
			_gtk_settings_monitor.changed.connect(on_gtk_settings_changed);
		}
		catch (Error e)
		{
			warning("Could not watch %s: %s", file.get_path(), e.message);
		}
	}

	private void on_gtk_settings_changed(File file, File? other, FileMonitorEvent event)
	{
		// Read the file once it is written, not half-way.
		if (event == FileMonitorEvent.CHANGED || event == FileMonitorEvent.ATTRIBUTE_CHANGED)
		{
			return;
		}

		var settings = Gtk.Settings.get_default();
		var key_file = new KeyFile();
		bool prefer_dark;
		try
		{
			key_file.load_from_file(file.get_path(), KeyFileFlags.NONE);
			prefer_dark = key_file.get_boolean("Settings", "gtk-application-prefer-dark-theme");
		}
		catch (Error e)
		{
			// Not stored there (any more): back to the session-wide value.
			settings.reset_property("gtk-application-prefer-dark-theme");
			return;
		}
		if (settings.gtk_application_prefer_dark_theme != prefer_dark)
		{
			settings.gtk_application_prefer_dark_theme = prefer_dark;
		}
	}

	private void on_theme_changed()
	{
		_theme_colors = OsdThemeColors.from_theme();
		update_colors();
		for (uint i = 0; i < _windows.length; i++)
		{
			var window = _windows.index(i);
			if (window != null)
			{
				window.queue_draw();
			}
		}
	}

	// Gives the windows their colours, each one on its own: the one set for
	// the notification, or else the theme's, or else the built-in one.
	private void update_colors()
	{
		for (uint i = 0; i < _windows.length; i++)
		{
			var window = _windows.index(i);
			if (window != null)
			{
				set_window_colors(window);
			}
		}
	}

	private void set_window_colors(AvizoWindow window)
	{
		var theme = _theme_colors;
		var fg = bar_fg_color_set ? bar_fg_color : theme != null ? theme.filled : DEFAULT_BAR_FG_COLOR;

		Gdk.RGBA text;
		if (text_color_set)
		{
			text = text_color;
		}
		else if (bar_fg_color_set)
		{
			text = bar_fg_color;
		}
		else
		{
			text = theme != null ? theme.text : DEFAULT_BAR_FG_COLOR;
		}

		window.background = background_set ? background : theme != null ? theme.background : DEFAULT_BACKGROUND;
		window.border_color = border_color_set ? border_color : theme != null ? theme.border : DEFAULT_BORDER_COLOR;
		window.bar_fg_color = fg;
		window.bar_bg_color = bar_bg_color_set ? bar_bg_color : theme != null ? theme.empty : DEFAULT_BAR_BG_COLOR;
		window.text_color = text;
		// The pictures take the colour of the text only where the theme gives
		// it; otherwise they look as without a theme.
		window.pictures_in_text_color = theme != null && !text_color_set && !bar_fg_color_set;
	}

	private void update_window_images()
	{
		for (uint i = 0; i < _windows.length; i++)
		{
			var window = _windows.index(i);
			if (window != null)
			{
				set_window_image(window);
			}
		}
	}

	private void set_window_image(AvizoWindow window)
	{
		if (_image_from_path)
		{
			window.image_path = _image_path;
		}
		else
		{
			window.image_resource = _image_resource;
		}
	}

	public void show(double seconds) throws DBusError, IOError
	{
		var display = Gdk.Display.get_default();
		var monitors = display.get_n_monitors();

		if (_windows.length < monitors)
		{
			_windows.set_size(monitors);
		}

		if (monitor >= monitors)
		{
			stderr.printf(@"Monitor: $(monitor) does not exist\n");
			return;
		}

		// With no monitor chosen, focused_output shows the notification only on
		// the focused output: one window that the compositor places (Wayland).
		var on_focused_output = monitor < 0 && focused_output && is_wayland(display);
		var target = on_focused_output ? 0 : monitor;

		// The colours of this notification, also for what is still shown.
		update_colors();

		for (int i = 0; i < monitors; i++)
		{
			if (target == -1 || target == i)
			{
				var window = _windows.index(i);
				if (window == null)
				{
					window = create_window(display);
					_windows.insert_val(i, window);
				}
				show_window(window, on_focused_output ? null : display.get_monitor(i));
			}
		}

		// Hide what an earlier notification left on other outputs.
		if (target != -1)
		{
			for (int i = 0; i < _windows.length; i++)
			{
				var window = _windows.index(i);
				if (i != target && window != null && window.get_visible())
				{
					window.hide_animated();
				}
			}
		}

		// D-Bus callers can send any double: NaN and negative times hide at
		// once, and times beyond MAX_SECONDS are cut to it.
		if (seconds.is_nan() || seconds < 0)
		{
			seconds = 0;
		}
		else if (seconds > MAX_SECONDS)
		{
			seconds = MAX_SECONDS;
		}

		var serial = ++_show_serial;
		Timeout.add((uint) (seconds * 1000), () =>
		{
			if (serial == _show_serial)
			{
				for (int i = 0; i < _windows.length; i++)
				{
					var window = _windows.index(i);
					if (window != null && window.get_visible())
					{
						window.hide_animated();
					}
				}
			}

			return false;
		});
	}

	private AvizoWindow create_window(Gdk.Display display)
	{
		var window = new AvizoWindow();

		foreach (var prop_name in props)
		{
			bind_property(prop_name, window, prop_name, BindingFlags.DEFAULT | BindingFlags.SYNC_CREATE);
		}
		set_window_colors(window);
		set_window_image(window);

		if (is_wayland(display))
		{
			GtkLayerShell.init_for_window(window);
			GtkLayerShell.set_layer(window, GtkLayerShell.Layer.OVERLAY);
			GtkLayerShell.set_anchor(window, GtkLayerShell.Edge.TOP, true);
			GtkLayerShell.set_anchor(window, GtkLayerShell.Edge.LEFT, true);
			GtkLayerShell.set_namespace(window, "avizo");
			GtkLayerShell.set_exclusive_zone(window, -1);
#if HAVE_LATEST_GTK_LAYER_SHELL
			GtkLayerShell.set_keyboard_mode(window, GtkLayerShell.KeyboardMode.NONE);
#else
			GtkLayerShell.set_keyboard_interactivity(window, false);
#endif
		}

		return window;
	}

	// Shows the window on the monitor, or on the focused output if it is null.
	private void show_window(AvizoWindow window, Gdk.Monitor? monitor)
	{
		if (monitor == null)
		{
			window.show_on_focused_output();
		}
		else if (is_wayland(monitor.get_display()))
		{
			window.show_on_monitor(monitor);
		}
		else
		{
			var margin_top = (int) Math.lround((monitor.workarea.height - height) * y_offset);
			var margin_left = (int) Math.lround((monitor.workarea.width - width) * x_offset);
			int x, y;
			window.set_position(Gtk.WindowPosition.CENTER);
			window.get_position(out x, out y);
			window.move(margin_left, margin_top);
			window.set_type_hint(Gdk.WindowTypeHint.NOTIFICATION);
			window.set_accept_focus(false);
			window.show_animated();
		}

		window.queue_draw();
	}
}

bool is_wayland(Gdk.Display? display)
{
	return display != null && display.get_type().is_a(get_wayland_type());
}

Gdk.RGBA rgba(int red, int green, int blue, double alpha)
{
	var o = Gdk.RGBA();
	o.red = red / 255.0;
	o.green = green / 255.0;
	o.blue = blue / 255.0;
	o.alpha = alpha;
	return o;
}

void on_bus_acquired(DBusConnection conn)
{
	try
	{
		conn.register_object("/org/danb/avizo/service", new AvizoService());
	}
	catch (IOError e)
	{
		stderr.printf("Could not register service\n");
	}
}

public void main(string[] args)
{
	Gtk.init(ref args);

	Bus.own_name(BusType.SESSION, "org.danb.avizo.service", BusNameOwnerFlags.NONE,
	             on_bus_acquired,
	             () => {},
	             () =>
	             {
	                 // Another instance owns the name (or the bus went away).
	                 stderr.printf("Could not acquire name\n");
	                 Process.exit(1);
	             });

	new AvizoService();

	Gtk.main();
}
