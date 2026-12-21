//! 课表、考试、成绩与空闲教室 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::RoutedResult;

use crate::command::args::{
    ClassroomArgs, ClassroomCommand, ExamArgs, ExamCommand, GradesArgs, GradesCommand,
    ScheduleArgs, ScheduleCommand,
};
use crate::command::execute::routed_readonly;
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::UbaaClient;

pub(in crate::command::execute) async fn run_routed_schedule(
    arguments: ScheduleArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        ScheduleCommand::Terms => {
            routed_readonly(client.schedule_terms().await, CliFeature::Schedule)
        }
        ScheduleCommand::Weeks { term } => {
            routed_readonly(client.schedule_weeks(&term).await, CliFeature::Schedule)
        }
        ScheduleCommand::Current { term, week } => routed_readonly(
            client.schedule_week(&term, week).await,
            CliFeature::Schedule,
        ),
        ScheduleCommand::Today => {
            routed_readonly(client.schedule_today().await, CliFeature::Schedule)
        }
    }
}

pub(in crate::command::execute) async fn run_routed_exam(
    arguments: ExamArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        ExamCommand::Terms => routed_readonly(client.exam_terms().await, CliFeature::Exam),
        ExamCommand::List { term } => {
            routed_readonly(client.exam_arrangement(&term).await, CliFeature::Exam)
        }
    }
}

pub(in crate::command::execute) async fn run_routed_grades(
    arguments: GradesArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        GradesCommand::Overview => {
            routed_readonly(client.grades_overview().await, CliFeature::Grades)
        }
        GradesCommand::List { term } => {
            routed_readonly(client.grades(&term).await, CliFeature::Grades)
        }
    }
}

pub(in crate::command::execute) async fn run_routed_classroom(
    arguments: ClassroomArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        ClassroomCommand::Search { campus, date } => routed_readonly(
            client.classroom_search(campus, &date).await,
            CliFeature::Classroom,
        ),
    }
}
