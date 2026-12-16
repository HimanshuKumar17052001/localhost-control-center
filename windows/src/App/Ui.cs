using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace Lcc.App;

/// A button that leaves the keyboard where it is when the mouse clicks it: WPF would give
/// it the focus, and with it bring the whole window forward.
sealed class QuietButton : Button
{
    protected override void OnMouseLeftButtonDown(System.Windows.Input.MouseButtonEventArgs e)
    {
        Focusable = false;
        base.OnMouseLeftButtonDown(e);
        Focusable = true;
    }
}

/// The few kinds of things the panel is made of.
static class Ui
{
    static readonly ResourceDictionary Theme = new() { Source = new Uri("pack://application:,,,/LocalhostControlCenter;component/Theme.xaml") };
    public static readonly FontFamily Sans = new("Segoe UI Variable Text, Segoe UI"), Mono = new("Cascadia Mono, Consolas"), Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    public static Brush Ink => (Brush)Theme["Ink"];
    public static Brush Quiet => (Brush)Theme["Quiet"];
    public static Brush Line => (Brush)Theme["Line"];
    public static Brush Hover => (Brush)Theme["Hover"];
    public static readonly Brush Green = Solid(0x73, 0xE6, 0x8C), Amber = Solid(0xFF, 0xBD, 0x52), Red = Solid(0xFF, 0x8F, 0x87), Blue = Solid(0x8C, 0xC7, 0xFF);

    public static void AddTheme(ResourceDictionary to) => to.MergedDictionaries.Add(Theme);

    public static Brush Solid(byte red, byte green, byte blue, byte alpha = 255)
    {
        var brush = new SolidColorBrush(Color.FromArgb(alpha, red, green, blue));
        brush.Freeze();
        return brush;
    }

    public static TextBlock Text(string text, double size = 13, Brush? color = null, bool mono = false, bool strong = false) => new()
    {
        Text = text, FontSize = size, Foreground = color ?? Ink, FontFamily = mono ? Mono : Sans, FontWeight = strong ? FontWeights.SemiBold : FontWeights.Normal,
        TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center,
    };

    public static TextBlock Icon(string glyph, Brush? color = null, double size = 13) => new()
    {
        Text = glyph, FontFamily = Icons, FontSize = size, Foreground = color ?? Quiet, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
    };

    public static Button Button(UIElement face, string name, Action click)
    {
        var button = new QuietButton { Content = face, Style = (Style)Theme["Face"], ToolTip = name };
        AutomationProperties.SetName(button, name);
        button.Click += (_, _) => click();
        return button;
    }

    public static Button IconButton(string glyph, string name, Action click, Brush? color = null)
    {
        var button = Button(Icon(glyph, color), name, click);
        (button.Width, button.Height, button.Padding) = (26, 26, new Thickness(0));
        return button;
    }

    /// A labeled button on a quiet fill.
    public static Button Action(string label, string name, Action click, string? glyph = null, Brush? color = null)
    {
        var face = new StackPanel { Orientation = Orientation.Horizontal };
        if (glyph is not null) { var icon = Icon(glyph, color ?? Ink, 11); icon.Margin = new Thickness(0, 0, 5, 0); face.Children.Add(icon); }
        face.Children.Add(Text(label, 11, strong: true));
        var button = Button(face, name, click);
        (button.Background, button.Padding) = (Solid(255, 255, 255, 23), new Thickness(8, 4, 8, 4));
        return button;
    }

    public static Button Quietly(string label, string name, Action click)
    {
        var button = Button(Text(label, 11, Quiet), name, click);
        button.Padding = new Thickness(4, 2, 4, 2);
        return button;
    }

    public static TextBox Field(string name)
    {
        var field = new TextBox { Style = (Style)Theme["Field"], FontFamily = Mono, FontSize = 12 };
        AutomationProperties.SetName(field, name);
        return field;
    }

    public static T At<T>(this T element, int column) where T : UIElement { Grid.SetColumn(element, column); return element; }

    /// A row: something in front, two lines, and buttons that show under the pointer or
    /// with the keyboard in it.
    public static FrameworkElement Row(UIElement lead, double leadWidth, UIElement title, string? detail, UIElement? atRest, params UIElement[] actions)
    {
        var lines = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0) };
        lines.Children.Add(title);
        if (detail is { Length: > 0 }) lines.Children.Add(Text(detail, 11, Quiet));
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center, Opacity = 0 };
        foreach (var action in actions) buttons.Children.Add(action);
        var grid = new Grid { Height = 38, Margin = new Thickness(8, 0, 8, 0) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(leadWidth) });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(lead.At(0));
        grid.Children.Add(lines.At(1));
        if (atRest is not null) grid.Children.Add(atRest.At(2));
        grid.Children.Add(buttons.At(2));
        var row = new Border { Child = grid, CornerRadius = new CornerRadius(8), Background = Brushes.Transparent };
        void Show()
        {
            bool shown = row.IsMouseOver || row.IsKeyboardFocusWithin;
            row.Background = shown ? Hover : Brushes.Transparent;
            buttons.Opacity = shown ? 1 : 0;
            if (atRest is not null && actions.Length > 0) atRest.Opacity = shown ? 0 : 1;
        }
        row.MouseEnter += (_, _) => Show();
        row.MouseLeave += (_, _) => Show();
        row.IsKeyboardFocusWithinChanged += (_, _) => Show();
        return row;
    }

    public static Border Badge(string text, Brush color, string help) => new()
    {
        BorderBrush = color, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(4), Padding = new Thickness(4, 0, 4, 1), Margin = new Thickness(6, 0, 0, 0),
        VerticalAlignment = VerticalAlignment.Center, ToolTip = help, Child = Text(text, 10, color, strong: true),
    };
}
