using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;

namespace Lcc.App;

/// The welcome at the top of the panel of a new install: a step per row, each with its own
/// button, and Done.
sealed partial class Panel
{
    readonly StackPanel welcome = new();

    void DrawWelcome()
    {
        if (!model.ShowsWelcome) { welcome.Visibility = Visibility.Collapsed; welcome.Children.Clear(); drawn.Remove(welcome); return; }
        welcome.Visibility = Visibility.Visible;
        var steps = model.WelcomeSteps();
        Draw(welcome, string.Join(';', steps.Select(step => $"{step.Title},{step.IsDone}")), () =>
        {
            welcome.Children.Clear();
            bool all = steps.All(step => step.IsDone);
            var card = new StackPanel { Margin = new Thickness(8, 6, 8, 6) };
            var top = new DockPanel();
            var finish = Ui.Quietly(all ? "Done" : "Skip", "Close the welcome for good. The menu has the same steps.", model.FinishWelcome);
            DockPanel.SetDock(finish, Dock.Right);
            top.Children.Add(finish);
            top.Children.Add(Ui.Text("Welcome", 13, strong: true));
            card.Children.Add(top);
            card.Children.Add(Ui.Text(all ? "All set. The menu has these steps too." : "Steps that change a file show the change first.", 11, Ui.Quiet));
            foreach (var step in steps)
            {
                var action = step.IsDone ? Array.Empty<UIElement>() : [Ui.Action(step.Button, $"{step.Title}: {step.Detail}", step.Do, "\uE72A", Ui.Blue)];
                var row = Ui.Row(Ui.Icon(step.IsDone ? "\uE73E" : "\uEA3A", step.IsDone ? Ui.Green : Ui.Quiet, 12), 26, Ui.Text(step.Title), step.IsDone ? "Done" : step.Detail, null, action);
                AutomationProperties.SetName(row, $"{step.Title}, {(step.IsDone ? "done" : "not done")}");
                card.Children.Add(row);
            }
            var box = new Border { Background = Ui.Hover, CornerRadius = new CornerRadius(8), Margin = new Thickness(0, 0, 0, 6), Child = card };
            AutomationProperties.SetName(box, "Welcome");
            welcome.Children.Add(box);
        });
    }
}
